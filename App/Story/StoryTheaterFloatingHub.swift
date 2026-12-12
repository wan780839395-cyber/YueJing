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

@MainActor
struct StoryTheaterFloatingQuickOrb: View {
    let style: StoryResolvedStyle
    let characterCount: Int
    let hasVariables: Bool
    let isVariablesExpanded: Bool
    let isBusy: Bool
    var shouldDock = false
    var scriptButtons: [String] = []
    let onOpenCharacterDeck: () -> Void
    let onOpenExtensionsAndTasks: () -> Void
    let onToggleVariables: () -> Void
    var onTriggerScriptButton: ((String) -> Void)? = nil

    @AppStorage("story.floatingOrb.dockRight") private var dockRight = true
    @AppStorage("story.floatingOrb.verticalFraction") private var verticalFraction: Double = 0.56

    @State private var isExpanded = false
    @State private var showAllScripts = false
    private var tucked: Bool { shouldDock && !isExpanded && !isDragging }
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let orbSize: CGFloat = 46
    private let edgeInset: CGFloat = 12

    private var goldRim: Color {
        style.isDark
            ? Color(red: 0.85, green: 0.69, blue: 0.42)
            : style.accent
    }

    var body: some View {
        GeometryReader { geo in
            let safeWidth = max(geo.size.width, 160)
            let safeHeight = max(geo.size.height, 260)
            let minY = max(118, safeHeight * 0.16)
            let maxY = max(minY + 40, safeHeight - 178)
            let clampedFraction = min(max(verticalFraction, 0.16), 0.76)
            let baseY = min(max(safeHeight * CGFloat(clampedFraction), minY), maxY)
            let baseX: CGFloat = dockRight
                ? (safeWidth - edgeInset - orbSize / 2)
                : (edgeInset + orbSize / 2)

            let currentX = tucked ? (dockRight ? safeWidth - orbSize / 2 : orbSize / 2)
                : min(max(baseX + dragTranslation.width, edgeInset + orbSize / 2), safeWidth - edgeInset - orbSize / 2)
            let currentY = min(max(baseY + dragTranslation.height, minY), maxY)
            let menuHeight = min(max(130, safeHeight - 120), CGFloat(174 + min(scriptButtons.count, 4) * 50 + (scriptButtons.count > 4 ? 54 : 0)))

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

                // Attach DragGesture BEFORE .position(...) using the parent's named coordinate space so
                // hit-testing stays strictly inside the 46x46 orb AND drag translation never jitters.
                orbButton
                    .frame(width: orbSize, height: orbSize)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .named("story.floatingOrb.canvas"))
                            .onChanged { value in
                                if !isDragging {
                                    isDragging = true
                                    if isExpanded {
                                        isExpanded = false
                                    }
                                }
                                dragTranslation = value.translation
                            }
                            .onEnded { value in
                                let finalX = baseX + value.translation.width
                                let finalY = min(max(baseY + value.translation.height, minY), maxY)
                                let nextDockRight = finalX >= safeWidth * 0.5
                                let nextFraction = Double(finalY / safeHeight)
                                let settle = {
                                    dockRight = nextDockRight
                                    verticalFraction = min(max(nextFraction, 0.16), 0.76)
                                    dragTranslation = .zero
                                    isDragging = false
                                }
                                StoryHaptics.selection()
                                if reduceMotion {
                                    settle()
                                } else {
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                        settle()
                                    }
                                }
                            }
                    )
                    .position(x: currentX, y: currentY)
                    .zIndex(3)
            }
            .coordinateSpace(name: "story.floatingOrb.canvas")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var orbButton: some View {
        Button {
            guard !isDragging else { return }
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
                Circle()
                    .fill(
                        LinearGradient(
                            colors: style.isDark
                                ? [Color(red: 0.14, green: 0.15, blue: 0.20).opacity(0.94), Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.96)]
                                : [style.surface.opacity(0.96), style.subtleSurface.opacity(0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: orbSize, height: orbSize)

                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [goldRim.opacity(0.9), goldRim.opacity(0.32), goldRim.opacity(0.8)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.25
                    )
                    .frame(width: orbSize, height: orbSize)

                Image(systemName: isExpanded ? "xmark" : "sparkles.rectangle.stack")
                    .font(.system(size: isExpanded ? 14 : 17, weight: .semibold))
                    .foregroundStyle(goldRim)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .shadow(color: Color.black.opacity(style.isDark ? 0.42 : 0.18), radius: 8, x: 0, y: 3)
            .scaleEffect(tucked ? 0.38 : 1, anchor: dockRight ? .trailing : .leading)
            .opacity(tucked ? 0.5 : 1)
            .frame(width: orbSize, height: orbSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryDeckButtonStyle())
        .onChange(of: shouldDock) { dock in if dock { collapseMenu() } }
        .scaleEffect(isDragging && !reduceMotion ? 1.08 : 1.0)
        .accessibilityLabel(isExpanded ? "收起悬浮快捷菜单" : "展开剧场悬浮快捷菜单")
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

            if !scriptButtons.isEmpty {
                Divider()
                    .overlay(goldRim.opacity(0.22))
                if scriptButtons.count > 4 {
                    Button(showAllScripts ? "只看前四项" : "全部脚本 · \(scriptButtons.count)") { showAllScripts.toggle() }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(StoryDeckButtonStyle())
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(style.accent)
                }
                ForEach(scriptButtons.prefix(showAllScripts ? scriptButtons.count : 4), id: \.self) { buttonTitle in
                    quickMenuRow(
                        icon: "bolt.circle",
                        title: buttonTitle,
                        badge: "触发",
                        isHighlighted: false,
                        disabled: isBusy,
                        accessibilityID: "story.floatingOrb.scriptButton.\(buttonTitle)"
                    ) {
                        collapseMenu()
                        onTriggerScriptButton?(buttonTitle)
                    }
                }
            }
        }
        .padding(10)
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
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isHighlighted ? goldRim : style.accent)
                    .frame(width: 24, height: 24)
                    .background((isHighlighted ? goldRim : style.accent).opacity(0.14), in: Circle())
                    .accessibilityHidden(true)

                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHighlighted ? goldRim : style.secondary)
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

// MARK: - 2. Translucent Scrim + Poker Hand Fan Character Deck Overlay (遮罩手牌角色卡)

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

    private enum DeckCard: Identifiable {
        case protagonist(StorySession, StoryCharacterVisualSheet?)
        case supporting(StoryCharacterVisualSheet)

        var id: String {
            switch self {
            case .protagonist(let s, _): return "protagonist-\(s.id.uuidString)"
            case .supporting(let sheet): return "supporting-\(sheet.id.uuidString)"
            }
        }

        var displayName: String {
            switch self {
            case .protagonist(let s, _): return s.roleName
            case .supporting(let sheet): return sheet.name
            }
        }

        var imagePath: String? {
            switch self {
            case .protagonist(_, let sheet): return sheet?.referenceImagePath
            case .supporting(let sheet): return sheet.referenceImagePath
            }
        }

        var visualSheet: StoryCharacterVisualSheet? {
            switch self {
            case .protagonist(_, let sheet): return sheet
            case .supporting(let sheet): return sheet
            }
        }
    }

    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @ObservedObject private var autoPortraitCoordinator = StoryCharacterAutoPortraitCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var visualSheets: [StoryCharacterVisualSheet] = []
    @State private var focusedIndex: Int = 0
    @State private var latestMention: [String: Int] = [:]
    @State private var fanDragOffset: CGFloat = 0
    @State private var drawnCardID: String? = nil
    @State private var isDrawnCardFlipped: Bool = false
    @State private var fullscreenImage: UIImage? = nil
    @State private var generatingPortraitID: UUID? = nil
    @State private var portraitStatusMessage: String? = nil
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var portraitTask: Task<Void, Never>? = nil

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.85, green: 0.69, blue: 0.42)
            : appearance.accent
    }

    private var protagonistVisualSheet: StoryCharacterVisualSheet? {
        visualSheets.first(where: { $0.isProtagonist })
            ?? visualSheets.first(where: { $0.name.caseInsensitiveCompare(session.roleName) == .orderedSame })
    }

    private var supportingVisualSheets: [StoryCharacterVisualSheet] {
        let protagonistID = protagonistVisualSheet?.id
        return visualSheets.filter { sheet in
            if let protagonistID, sheet.id == protagonistID { return false }
            if sheet.isProtagonist { return false }
            return sheet.name.caseInsensitiveCompare(session.roleName) != .orderedSame
        }
    }

    private var deckCards: [DeckCard] {
        [.protagonist(session, protagonistVisualSheet)]
            + supportingVisualSheets.map { .supporting($0) }
    }

    private var safeFocusedIndex: Int {
        guard !deckCards.isEmpty else { return 0 }
        return min(max(0, focusedIndex), deckCards.count - 1)
    }

    private var drawnCard: DeckCard? {
        guard let drawnCardID else { return nil }
        return deckCards.first(where: { $0.id == drawnCardID })
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Translucent backdrop scrim so the underlying AI story theater stays softly visible.
                LinearGradient(
                    colors: [
                        Color.black.opacity(style.isDark ? 0.62 : 0.48),
                        Color.black.opacity(style.isDark ? 0.48 : 0.36),
                        Color.black.opacity(style.isDark ? 0.72 : 0.56)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .onTapGesture {
                    handleScrimTap()
                }

                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    if let portraitStatusMessage {
                        Text(portraitStatusMessage)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.62), in: Capsule())
                            .padding(.top, 8)
                    }

                    if let activeDrawn = drawnCard {
                        Spacer(minLength: 10)
                        drawnCardStage(activeDrawn, availableSize: geo.size)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                        Spacer(minLength: 10)
                    } else {
                        Spacer(minLength: 10)
                        handFanStage(availableSize: geo.size)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        Spacer(minLength: 10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if let img = fullscreenImage {
                StoryFullScreenImageViewer(image: img) {
                    fullscreenImage = nil
                }
                .zIndex(50)
            }
        }
        .onAppear {
            reloadVisualSheets()
        }
        .task(id: deckCards[safeFocusedIndex].id) {
            let card = deckCards[safeFocusedIndex]
            guard latestMention[card.id] == nil else { return }
            let names = ([card.displayName] + (card.visualSheet?.aliases ?? [])).filter { !$0.isEmpty }
            let sequence = await Self.findLastMention(names: names, turns: turns)
            guard !Task.isCancelled else { return }
            latestMention[card.id] = sequence
        }
        .onChange(of: autoPortraitCoordinator.lastUpdatedToken) { _ in
            reloadVisualSheets()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            portraitTask?.cancel()
            portraitTask = nil
        }
        .accessibilityIdentifier("story.handDeck.overlay")
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.rectangle.stack")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(goldAccent)
                        .accessibilityHidden(true)
                    Text("角色手牌")
                        .font(.system(.subheadline, design: .serif).weight(.bold))
                        .foregroundStyle(Color.white)
                    Text("\(deckCards.count) 张")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.88))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                Text(drawnCard == nil ? "轻扫选牌 · 上抽细看" : "双击翻面 · 从顶部下滑归位")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.75))
            }

            Spacer(minLength: 8)

            Button {
                StoryHaptics.selection()
                onDismiss()
                onOpenVisualManager()
            } label: {
                Label("形象库", systemImage: "photo.badge.plus")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(StoryDeckButtonStyle())
            .accessibilityIdentifier("story.handDeck.openVisuals")

            Button {
                StoryHaptics.selection()
                onDismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                    Text("收起")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.55), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(StoryDeckButtonStyle())
            .accessibilityLabel("收起角色手牌")
            .accessibilityIdentifier("story.handDeck.close")
        }
    }

    // MARK: - Poker Hand Fan Stage

    nonisolated private static func findLastMention(names: [String], turns: [StoryTurn]) async -> Int {
        for turn in turns.reversed() {
            if Task.isCancelled { return 0 }
            let prose = StoryThinkingExtractor.extract(from: turn.narration).prose
            if names.contains(where: { prose.localizedCaseInsensitiveContains($0) || turn.action.localizedCaseInsensitiveContains($0) }) {
                return turn.sequence
            }
        }
        return 0
    }

    private func handFanStage(availableSize: CGSize) -> some View {
        let cards = deckCards
        let activeIdx = safeFocusedIndex
        let window = max(0, activeIdx - 2)..<min(cards.count, activeIdx + 3)
        let maxFanWidthByHeight = max(168, (availableSize.height * 0.50) * (3.0 / 4.0))
        let miniWidth = min(maxFanWidthByHeight, min(250, max(168, availableSize.width * 0.56)))
        let miniHeight = miniWidth * (4.0 / 3.0)
        let spreadStep = min(84, max(54, (availableSize.width - miniWidth) / CGFloat(max(2, min(cards.count, 5)))))
        let dragDelta = fanDragOffset / max(spreadStep, 52)

        return VStack(spacing: 14) {
            if cards.indices.contains(activeIdx) {
                let focusedCard = cards[activeIdx]
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(focusedCard.displayName)
                            .font(.system(.headline, design: .serif).weight(.bold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                        let last = latestMention[focusedCard.id] ?? 0
                        Text(last > 0 ? "\(cardBadgeTitle(for: focusedCard)) · 第 \(last) 幕提及" : cardSubtitle(for: focusedCard))
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.8))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button {
                        drawCard(focusedCard)
                    } label: {
                        Label("抽牌细看", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.black.opacity(0.92))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(goldAccent, in: Capsule())
                    }
                    .buttonStyle(StoryDeckButtonStyle())
                    .accessibilityIdentifier("story.handDeck.drawFocused")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.54), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(goldAccent.opacity(0.45), lineWidth: 0.8)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 20)
            }

            // Curved Poker-Hand Arc
            ZStack {
                ForEach(window, id: \.self) { index in
                    let card = cards[index]
                    let delta = CGFloat(index - activeIdx) + dragDelta
                    let absDelta = abs(delta)
                    let isFocused = (index == activeIdx)
                    let angle = Double(delta) * 9.5
                    let xShift = delta * spreadStep
                    let yArc = absDelta * absDelta * 14.0 + (isFocused ? -26 : 0)
                    let scale = isFocused ? 1.08 : max(0.82, 0.96 - absDelta * 0.045)
                    let opacity = absDelta > 3.5 ? max(0.0, 1.0 - Double(absDelta - 3.5)) : 1.0

                    fanMiniCard(card, width: miniWidth, height: miniHeight, isFocused: isFocused)
                        .scaleEffect(scale)
                        .rotationEffect(.degrees(reduceMotion ? 0 : angle), anchor: .bottom)
                        .offset(x: xShift, y: yArc)
                        .opacity(opacity)
                        .zIndex(isFocused ? 100 : Double(50 - abs(index - activeIdx)))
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
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if !reduceMotion { fanDragOffset = min(spreadStep, max(-spreadStep, value.translation.width)) }
                    }
                    .onEnded { value in
                        if value.translation.height < -48, abs(value.translation.height) > abs(value.translation.width),
                           cards.indices.contains(activeIdx) {
                            fanDragOffset = 0
                            drawCard(cards[activeIdx])
                            return
                        }
                        let stepThreshold = max(36, spreadStep * 0.72)
                        let predicted = value.predictedEndTranslation.width * 0.55 + value.translation.width * 0.45
                        let rawShift = Int((-predicted / stepThreshold).rounded())
                        let clampedShift = max(-2, min(2, rawShift))
                        let nextIndex = min(max(0, activeIdx + clampedShift), max(0, cards.count - 1))
                        if nextIndex != activeIdx {
                            StoryHaptics.selection()
                        }
                        if reduceMotion {
                            focusedIndex = nextIndex
                            fanDragOffset = 0
                        } else {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                focusedIndex = nextIndex
                                fanDragOffset = 0
                            }
                        }
                    }
            )
            .padding(.bottom, 22)
        }
    }

    private func fanMiniCard(_ card: DeckCard, width: CGFloat, height: CGFloat, isFocused: Bool) -> some View {
        let tint = cardAccent(for: card)
        return ZStack(alignment: .bottomLeading) {
            portraitImageOrMonogram(name: card.displayName, imagePath: card.imagePath, tint: tint, maxPixelSize: Int(height * UIScreen.main.scale), onTapImage: nil)

            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.84)],
                startPoint: UnitPoint(x: 0.5, y: 0.48),
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 3) {
                Text(cardBadgeTitle(for: card))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isProtagonistCard(card) ? Color.black.opacity(0.9) : Color.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint, in: Capsule())

                Text(card.displayName)
                    .font(.system(.caption, design: .serif).weight(.bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            .padding(9)
            .allowsHitTesting(false)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isFocused ? tint : tint.opacity(0.45),
                    lineWidth: isFocused ? 1.8 : 0.9
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(isFocused ? 0.52 : 0.34),
            radius: isFocused ? 14 : 7,
            x: 0,
            y: isFocused ? 8 : 4
        )
    }

    // MARK: - Centered Drawn 3:4 Card Stage

    private func drawnCardStage(_ card: DeckCard, availableSize: CGSize) -> some View {
        let maxWidthByHeight = max(240, (availableSize.height - 156) * (3.0 / 4.0))
        let cardWidth = min(availableSize.width - 28, min(420, maxWidthByHeight))
        let tint = cardAccent(for: card)

        return VStack(spacing: 14) {
            StoryCollectible3DCard(
                isFlipped: $isDrawnCardFlipped,
                borderTint: tint,
                isDarkSurface: appearance.isDarkSurface
            ) {
                drawnCardFront(card, tint: tint)
            } back: {
                drawnCardBack(card, tint: tint)
            }
            .frame(width: cardWidth)
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
                // On the back, leave the scrollable dossier alone except for the header.
                guard !isDrawnCardFlipped || value.startLocation.y < 64,
                      value.translation.height > 64, value.translation.height > abs(value.translation.width) * 1.4 else { return }
                returnDrawnCardToHand()
            })
            .accessibilityIdentifier("story.handDeck.drawnCard")

            HStack(spacing: 10) {
                if deckCards.count > 1 {
                    Button {
                        stepDrawnCard(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(StoryDeckButtonStyle())
                    .accessibilityLabel("上一张角色卡")
                }

                Button {
                    StoryHaptics.selection()
                    returnDrawnCardToHand()
                } label: {
                    Label("放回手牌", systemImage: "rectangle.stack")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                                .allowsHitTesting(false)
                        }
                }
                .buttonStyle(StoryDeckButtonStyle())
                .accessibilityIdentifier("story.handDeck.returnToHand")

                Button {
                    StoryHaptics.selection()
                    isDrawnCardFlipped.toggle()
                } label: {
                    Label(isDrawnCardFlipped ? "看正面" : "翻看背面", systemImage: "rectangle.2.swap")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.black.opacity(0.92))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(tint, in: Capsule())
                }
                .buttonStyle(StoryDeckButtonStyle())
                .accessibilityIdentifier("story.handDeck.flipDrawn")

                if deckCards.count > 1 {
                    Button {
                        stepDrawnCard(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(StoryDeckButtonStyle())
                    .accessibilityLabel("下一张角色卡")
                }
            }
        }
    }

    @ViewBuilder
    private func drawnCardFront(_ card: DeckCard, tint: Color) -> some View {
        ZStack(alignment: .bottomLeading) {
            portraitImageOrMonogram(
                name: card.displayName,
                imagePath: card.imagePath,
                tint: tint,
                maxPixelSize: Int(540 * UIScreen.main.scale),
                onTapImage: { img in
                    fullscreenImage = img
                }
            )

            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.32), Color.black.opacity(0.88)],
                startPoint: UnitPoint(x: 0.5, y: 0.45),
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(card.displayName)
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                    Text(cardBadgeTitle(for: card))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isProtagonistCard(card) ? Color.black.opacity(0.92) : Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tint, in: Capsule())
                }

                frontMetadataLine(card)

                Text(cardSummaryLine(for: card))
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        StoryHaptics.selection()
                        let name = card.displayName
                        onDismiss()
                        onCallCharacter(name)
                    } label: {
                        Label("@ 调用进本幕", systemImage: "at")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isProtagonistCard(card) ? Color.black.opacity(0.92) : Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(tint, in: Capsule())
                    }
                    .buttonStyle(StoryDeckButtonStyle())
                    .accessibilityIdentifier("story.handDeck.callCharacter")

                    Spacer(minLength: 4)

                    Text("点立绘大图 · 双击翻面")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.76))
                }
            }
            .padding(14)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                StoryHaptics.selection()
                isDrawnCardFlipped = true
            } label: {
                Label("翻面", systemImage: "rectangle.2.swap")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.5), in: Capsule())
            }
            .buttonStyle(StoryDeckButtonStyle())
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardBackdropGradient)
    }

    @ViewBuilder
    private func frontMetadataLine(_ card: DeckCard) -> some View {
        switch card {
        case .protagonist(let s, _):
            let gender = s.profile?.gender.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let age = s.profile?.age.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            HStack(spacing: 6) {
                if !gender.isEmpty {
                    metaPill(gender)
                }
                if !age.isEmpty {
                    metaPill(age)
                }
                metaPill(s.roleKind == .canon ? "原著角色" : "原创角色")
            }
        case .supporting(let sheet):
            let roleTag = sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !roleTag.isEmpty {
                metaPill(roleTag)
            }
        }
    }

    private func metaPill(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.18), in: Capsule())
            .lineLimit(1)
    }

    @ViewBuilder
    private func drawnCardBack(_ card: DeckCard, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(card.displayName) · \(isProtagonistCard(card) ? "背面档案" : "羁绊档案")")
                    .font(.system(.subheadline, design: .serif).weight(.bold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    StoryHaptics.selection()
                    isDrawnCardFlipped = false
                } label: {
                    Label("正面", systemImage: "rectangle.2.swap")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.16), in: Capsule())
                }
                .buttonStyle(StoryDeckButtonStyle())
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9) {
                    switch card {
                    case .protagonist(let s, let sheet):
                        if let attrs = s.profile?.attributes, attrs.enabled {
                            StoryAttributeRadarView(
                                attributes: attrs,
                                appearance: appearance,
                                goldAccent: goldAccent
                            )
                        }
                        let traits = (s.profile?.pickedTraits ?? []) + (s.profile?.rolledTraits ?? [])
                        if !traits.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(traits) { trait in
                                        Text("\(trait.tier.title)·\(trait.name)")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(goldAccent)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(goldAccent.opacity(0.15), in: Capsule())
                                    }
                                }
                            }
                        }
                        if let polished = s.profile?.polishedDossier?.trimmingCharacters(in: .whitespacesAndNewlines), !polished.isEmpty {
                            dossierRow(label: "人物小传", value: polished)
                        }
                        if let realm = s.profile?.realm, !realm.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            dossierRow(label: "境界", value: realm.summary.isEmpty ? realm.name : "\(realm.name)（\(realm.summary)）")
                        }
                        dossierRow(label: "身份与立场", value: s.profile?.identity ?? "")
                        dossierRow(label: "性格与腔调", value: s.profile?.personality ?? "")
                        dossierRow(label: "出身来历", value: s.profile?.background ?? "")
                        dossierRow(label: "入场契机", value: s.profile?.entryHook ?? "")
                        if let anchor = sheet?.appearanceAnchor {
                            dossierRow(label: "外貌锚点", value: anchor)
                        }
                    case .supporting(let sheet):
                        dossierRow(label: "当前羁绊", value: "\(sheet.favorabilityTier.displayTitle) · \(sheet.favorabilityTier.promptDescription)")
                        dossierRow(label: "最新印象", value: sheet.favorabilityImpression)
                        dossierRow(label: "变动原因", value: sheet.favorabilityReason)
                        dossierRow(label: "最近变化", value: sheet.lastChangeNote)
                        DisclosureGroup("更多形象设定") {
                            dossierRow(label: "外貌锚点", value: sheet.appearanceTokens)
                            dossierRow(label: "常驻装束", value: sheet.outfitTokens)
                            dossierRow(label: "武器与随身物", value: sheet.weaponAndPropsTokens)
                        }
                        .font(.caption).frame(minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let isDrawing = generatingPortraitID != nil && generatingPortraitID == card.visualSheet?.id
                    let hasPortrait = card.imagePath?.isEmpty == false
                    Button {
                        StoryHaptics.selection()
                        triggerPortraitGeneration(for: card)
                    } label: {
                        HStack(spacing: 5) {
                            if isDrawing {
                                ProgressView()
                                    .tint(tint)
                                    .scaleEffect(0.66)
                            } else {
                                Image(systemName: hasPortrait ? "arrow.clockwise" : "sparkles")
                                    .font(.caption2.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(isDrawing ? "绘制中…" : (hasPortrait ? "重绘 3:4 定妆照" : "生成 3:4 定妆照"))
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tint.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(StoryDeckButtonStyle())
                    .disabled(generatingPortraitID != nil)
                    .accessibilityIdentifier("story.handDeck.regeneratePortrait")

                    if isProtagonistCard(card) {
                        Button {
                            StoryHaptics.selection()
                            onDismiss()
                            onOpenProfileEditor()
                        } label: {
                            Label("编辑卡册", systemImage: "pencil")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(appearance.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(StoryDeckButtonStyle())
                        .accessibilityIdentifier("story.handDeck.editProfile")
                    }
                }
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        maxPixelSize: Int,
        onTapImage: ((UIImage) -> Void)?
    ) -> some View {
        let monogram = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        StoryCachedLocalImageView(
            path: imagePath,
            maxPixelSize: maxPixelSize,
            alignment: .top,
            onTapImage: onTapImage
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
                Circle()
                    .strokeBorder(tint.opacity(0.45), lineWidth: 1.1)
                    .frame(width: 68, height: 68)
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
        case .supporting(let sheet):
            switch sheet.favorabilityTier {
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
        case .supporting(let sheet): return sheet.favorabilityTier.displayTitle
        }
    }

    private func cardSubtitle(for card: DeckCard) -> String {
        switch card {
        case .protagonist(let s, _):
            let parts = [s.profile?.gender, s.profile?.age, s.profile?.realm?.name]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? "本局主角 · 3:4 收藏卡" : parts.joined(separator: " · ")
        case .supporting(let sheet):
            let tag = sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines)
            return tag.isEmpty ? sheet.favorabilityTier.displayTitle : "\(sheet.favorabilityTier.displayTitle) · \(tag)"
        }
    }

    private func cardSummaryLine(for card: DeckCard) -> String {
        switch card {
        case .protagonist(let s, _):
            let candidates = [s.profile?.personality, s.profile?.identity, s.profile?.entryHook]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return candidates.first ?? "轻点「翻面」查看角色档案与六维雷达图。"
        case .supporting(let sheet):
            let imp = sheet.favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines)
            return imp.isEmpty ? sheet.favorabilityTier.promptDescription : imp
        }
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
        guard deckCards.indices.contains(index) else { return }
        StoryHaptics.selection()
        if reduceMotion {
            focusedIndex = index
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                focusedIndex = index
            }
        }
    }

    private func drawCard(_ card: DeckCard) {
        StoryHaptics.selection()
        let action = {
            if let idx = deckCards.firstIndex(where: { $0.id == card.id }) {
                focusedIndex = idx
            }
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
        StoryHaptics.selection()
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

    private func reloadVisualSheets() {
        let targetSessionID = session.id
        loadTask?.cancel()
        loadTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                StoryCharacterVisualStore.load(sessionID: targetSessionID)
            }.value
            await MainActor.run {
                guard !Task.isCancelled else { return }
                visualSheets = loaded
                if focusedIndex >= deckCards.count {
                    focusedIndex = max(0, deckCards.count - 1)
                }
            }
        }
    }

    private func triggerPortraitGeneration(for card: DeckCard) {
        portraitStatusMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            portraitStatusMessage = "请先在模型设置中配置生图模型。"
            return
        }
        let targetSheet: StoryCharacterVisualSheet?
        let targetProfile: StoryCharacterProfile?
        switch card {
        case .protagonist(let s, let existing):
            targetSheet = existing ?? StoryCharacterAutoPortraitCoordinator.ensureProtagonistSheetIfNeeded(
                sessionID: s.id,
                protagonistName: s.roleName
            )
            targetProfile = s.profile
        case .supporting(let sheet):
            targetSheet = sheet
            targetProfile = nil
        }
        guard let sheet = targetSheet else { return }

        let targetSessionID = session.id
        let stylePreset = imageStyleStore.selectedPreset
        let stylePrompt = StoryCharacterAutoPortraitCoordinator.resolvedWorldAnchorPrompt(
            sessionID: targetSessionID,
            fallbackGenre: .general
        )
        let directory = StoryCharacterAutoPortraitCoordinator.portraitsDirectory
        let turnIndex = max(
            sheet.effectiveTurnIndex,
            StoryContinuityLedgerStore.loadStateAnchor(sessionID: targetSessionID).effectiveTurnIndex
        )
        generatingPortraitID = sheet.id
        portraitTask?.cancel()
        portraitTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "story.handDeck.portrait")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                StoryActiveRequestLifecycle.shared.end(lease)
                generatingPortraitID = nil
                portraitTask = nil
            }
            do {
                _ = try await StoryImageGenerator.generateCharacterPortrait(
                    for: sheet,
                    stylePrompt: stylePrompt,
                    configuration: config,
                    sessionID: targetSessionID,
                    effectiveTurnIndex: turnIndex,
                    directory: directory,
                    profile: targetProfile,
                    stylePreset: stylePreset,
                    automatic: false
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: targetSessionID, role: .portrait, durationMs: durationMs)
                guard !Task.isCancelled else { return }
                reloadVisualSheets()
                StoryHaptics.success()
                portraitStatusMessage = "已更新「\(sheet.name)」3:4 定妆照。"
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: targetSessionID, role: .portrait, durationMs: durationMs)
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: targetSessionID, role: .portrait, error: error, durationMs: durationMs)
                portraitStatusMessage = "定妆照生成失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))"
            }
        }
    }
}
