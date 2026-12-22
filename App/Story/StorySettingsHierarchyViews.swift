import Combine
import Foundation
import ReaderDomain
import SwiftUI

// MARK: - Shared "浑仪书阁" Hierarchical Settings Primitives

@MainActor
struct StoryConfigGroupCard<Content: View>: View {
    let title: String
    let appearance: LibraryAppearance
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(appearance.accent)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .tracking(0.35)
                    .foregroundStyle(appearance.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)

            content()
                .background(
                    appearance.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
    }
}

@MainActor
struct StorySettingIcon: View {
    let name: String
    let appearance: LibraryAppearance
    var body: some View {
        Image(systemName: StorySafeSymbol.resolved(name, fallback: "slider.horizontal.3"))
            .font(.system(size: 16, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(appearance.accent)
            .frame(width: 32, height: 32)
            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Use one color source for the navigation bar, parchment and system controls.
/// Keep the view local to this destination, never override the theater's scheme.
extension View {
    @MainActor func storyToolSurface(_ appearance: LibraryAppearance) -> some View {
        scrollContentBackground(.hidden)
            .background {
                appearance.page.ignoresSafeArea()
                StoryPaperSurface(dark: appearance.isDarkSurface, tint: appearance.accent).ignoresSafeArea()
            }
            .tint(appearance.accent)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .scrollDismissesKeyboard(.interactively)
    }
}

@MainActor
struct StoryToolHeading: View {
    let appearance: LibraryAppearance
    let icon: String
    let title: String
    let detail: String
    var titleIdentifier: String? = nil

    @ViewBuilder private var heading: some View {
        if let titleIdentifier { Text(title).accessibilityIdentifier(titleIdentifier) }
        else { Text(title) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StorySettingIcon(name: icon, appearance: appearance)
            VStack(alignment: .leading, spacing: 5) {
                heading.font(.system(.headline, design: .serif))
                    .foregroundStyle(appearance.foreground)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(appearance.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: titleIdentifier == nil ? .combine : .contain)
    }
}

@MainActor
struct StoryConfigActionRow: View {
    let appearance: LibraryAppearance
    let icon: String
    let title: String
    let subtitle: String
    let badgeText: String
    @Environment(\.dynamicTypeSize) private var typeSize
    let isHighlighted: Bool

    private var value: some View {
        Text(badgeText).font(.footnote.monospacedDigit())
            .foregroundStyle(isHighlighted ? appearance.accent : appearance.secondary)
            .accessibilityLabel(badgeText)
    }

    var body: some View {
        let inlineBadge = !badgeText.isEmpty && typeSize <= .large && badgeText.dropFirst(5).isEmpty
        HStack(alignment: .center, spacing: 12) {
            StorySettingIcon(name: icon, appearance: appearance)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.callout.weight(.medium)).foregroundStyle(appearance.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if inlineBadge { value }
                }
                Text(subtitle).font(.footnote).foregroundStyle(appearance.secondary)
                if !inlineBadge && !badgeText.isEmpty { value }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold)).foregroundStyle(appearance.secondary.opacity(0.6))
                .fixedSize().accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Shared option styling for the launch and in-session settings pages.
@MainActor
struct StorySettingChoice: View {
    let title: String
    let selected: Bool
    let appearance: LibraryAppearance
    let action: () -> Void

    var body: some View {
        let selectedInk = appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(selected ? selectedInk : appearance.foreground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .background(selected ? appearance.accent : appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
struct StoryConfigRowDivider: View {
    let appearance: LibraryAppearance

    var body: some View {
        Divider()
            .overlay(appearance.edge.opacity(0.55))
            .padding(.leading, 56)
    }
}

@MainActor
struct StoryConfigImportBanner: View {
    let appearance: LibraryAppearance
    let message: String
    let isError: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "checkmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isError ? appearance.sealAccent : appearance.accent)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? appearance.sealAccent : appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isError ? appearance.sealSoft.opacity(0.55) : appearance.accentSoft.opacity(0.45))
    }
}

@MainActor
struct StoryConfigCardQuickStartBar: View {
    let appearance: LibraryAppearance
    let cardName: String
    let hasFirstMessage: Bool
    let isStarting: Bool
    let onStart: () -> Void

    private var displayName: String {
        let trimmed = cardName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "当前角色卡" : trimmed
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        StoryFittingRow(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("直接用「\(displayName)」开局")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(hasFirstMessage ? "将带入角色卡首条开场白" : "将按角色卡设定创建新故事")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onStart) {
                HStack(spacing: 5) {
                    if isStarting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(primaryButtonForeground)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Text(isStarting ? "建局中…" : "用此卡开局")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(primaryButtonForeground)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minWidth: 44, minHeight: 44)
                .background(appearance.accent, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(isStarting)
            .accessibilityIdentifier("story.config.quickStartFromCard")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(appearance.subtleSurface.opacity(0.65))
    }
}

// MARK: - Shared Level-2 Subpage: 正文生图与导演规则

/// Only display names cross back to the settings UI. Changing the follow-chat
/// switch can then update the label without another trip through the keychain.
struct StoryIllustrationRouteSummary: Equatable, Sendable {
    typealias Role = StoryDirectorRouting.Role
    private typealias Reading = Result<String?, StoryDirectorRouting.Issue>
    private let chat: Reading
    private let image: Reading
    private let dedicated: Bool
    private let text: Reading

    var inlineModel: String? { try? chat.get() }
    var imageModel: String? { try? image.get() }
    var imageProblem: String? {
        if case .failure(let issue) = image { return issue.message }
        return nil
    }

    private func choice(_ follow: Bool) throws -> (role: Role, value: String) {
        try StoryDirectorRouting.choose(dedicated: dedicated, followChat: follow) { role in
            try (role == .chat ? chat : text).get()
        }
    }

    func directorLabel(followChat: Bool) -> String? {
        guard let (role, value) = try? choice(followChat) else { return nil }
        switch role {
        case .director: return "专用 · \(value)"
        case .summary: return "摘要 · \(value)"
        case .chat: return "主对话 · \(value)"
        case .image: return nil
        }
    }

    func directorProblem(followChat: Bool) -> String? {
        do { _ = try choice(followChat); return nil }
        catch let issue as StoryDirectorRouting.Issue { return issue.message }
        catch { return StoryDirectorRouting.Issue.unavailable(.director).message }
    }

    static func load(
        hasDedicated: @Sendable () -> Bool = { StoryDirectorRouting.dedicated },
        model: @Sendable (Role) throws -> String? = { role in
            if role == .image { return try StoryImageModelVault.load()?.model }
            return try StoryDirectorRouting.textModel(role)?.model
        }
    ) async -> Self {
        func read(_ role: Role) -> Reading {
            do { return .success(try model(role)) }
            catch { return .failure(.unavailable(role)) }
        }
        let dedicated = hasDedicated()
        return Self(chat: read(.chat), image: read(.image), dedicated: dedicated,
                    text: read(dedicated ? .director : .summary))
    }
}

@MainActor
struct StoryIllustrationSettingsSubpage: View {
    let appearance: LibraryAppearance

    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @State private var maxConcurrentImages: Int = StoryImageRuntimeSettings.maxConcurrent()
    @Environment(\.storyCurrentSessionID) private var currentSessionID
    @ObservedObject private var directorActivity = StoryDirectorActivity.shared
    @AppStorage(StoryInlineImageGuidance.autoIllustrateKey) private var automaticDirection = true
    @AppStorage(StoryInlineImageGuidance.modeKey) private var mode = StoryInlineImageGuidance.mode().rawValue
    @AppStorage(StoryInlineImageGuidance.directorFollowChatKey) private var followChat = false
    @State private var routes: StoryIllustrationRouteSummary?
    @State private var routeRevision = UUID()
    @State private var isPresentingImageStylePicker = false

    private var imageRoute: String {
        guard let routes else { return "正在读取生图配置…" }
        return routes.imageModel.map { "生图 · \($0)" } ?? routes.imageProblem ?? "未配置生图模型"
    }

    private var directorRoute: String {
        switch StoryInlineImageGuidance.Mode(rawValue: mode) {
        case .directImage: return "本地选段，直接交给生图模型构图。无需额外文字请求。"
        case .directorAPI:
            guard let routes else { return "正在读取导演配置…" }
            return routes.directorLabel(followChat: followChat) ?? routes.directorProblem(followChat: followChat) ?? "未配置导演模型"
        case .inline:
            guard let routes else { return "正在读取主对话配置…" }
            return routes.inlineModel.map { "主对话直出 · \($0)" } ?? "未配置主对话模型"
        case .off, nil: return "未开启镜头提炼，仍可手动配图"
        }
    }

    var body: some View {
        let activeStyle = imageStyleStore.selectedPreset
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                StoryConfigGroupCard(title: "从文字到画面", appearance: appearance) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: Binding(
                            get: { StoryInlineImageGuidance.Mode(rawValue: mode)?.usesPostProcessing == true && automaticDirection },
                            set: { automaticDirection = $0 }
                        )) {
                            Label("① 自动选择镜头", systemImage: "viewfinder")
                                .font(.subheadline.weight(.semibold))
                        }
                        .disabled(StoryInlineImageGuidance.Mode(rawValue: mode)?.usesPostProcessing != true)
                        .accessibilityIdentifier("story.settings.inlineImageGuidance.autoIllustrate")
                        Text(directorRoute).font(.caption).foregroundStyle(appearance.secondary)
                        if let sid = currentSessionID, let reason = directorActivity.latestSkipBySession[sid] {
                            Text("本局最近跳过：\(reason)").font(.caption).foregroundStyle(appearance.sealAccent)
                        }
                        HStack {
                            Image(systemName: "arrow.down")
                            Text("镜头卡片 · 可先提炼，稍后手动绘制")
                        }
                        .font(.caption2).foregroundStyle(appearance.secondary)
                        Toggle(isOn: $autoGenerateImages) {
                            Label("② 自动绘制画面", systemImage: StorySafeSymbol.resolved("photo.artframe", fallback: "photo"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityIdentifier("story.settings.autoGenerateImages")
                        Text(imageRoute)
                            .font(.caption).foregroundStyle(appearance.secondary)
                        if !autoGenerateImages {
                            Text("只显示已缓存的画面；新镜头需手动生成。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                        }
                        Divider()
                        StoryPortraitAutoToggle()
                    }
                    .padding(14)
                }
                StoryConfigGroupCard(title: "画风与绘图执行", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button {
                            StoryHaptics.selection()
                            isPresentingImageStylePicker = true
                        } label: {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "paintpalette",
                                title: "默认生图主画风",
                                subtitle: activeStyle.subtitle.isEmpty ? "管理内置与自定义生图画风提示词" : activeStyle.subtitle,
                                badgeText: activeStyle.name,
                                isHighlighted: activeStyle.id != "default"
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.config.imageStyle")

                        StoryConfigRowDivider(appearance: appearance)


                        VStack(alignment: .leading, spacing: 8) {
                            StoryFittingRow(spacing: 6) {
                                Text("同时绘制上限")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(appearance.foreground)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("最多 \(maxConcurrentImages) 张并发")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(appearance.secondary)
                            }
                            StoryFittingRow(spacing: 6) {
                                ForEach(1...4, id: \.self) { count in
                                    StorySettingChoice(title: "\(count) 张", selected: maxConcurrentImages == count, appearance: appearance) {
                                        StoryHaptics.selection()
                                        maxConcurrentImages = count
                                        StoryImageRuntimeSettings.setMaxConcurrent(count)
                                    }
                                    .accessibilityIdentifier("story.settings.maxConcurrent.\(count)")
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }

                StoryConfigGroupCard(title: "锚点配图与导演规则", appearance: appearance) {
                    StoryInlineImageGuidanceSettingsCard(
                        appearance: appearance,
                        accessibilityPrefix: "story.settings.inlineImageGuidance",
                        showsDirectorToggle: false
                    )
                    .padding(14)
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .navigationTitle("正文生图与导演规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .sheet(isPresented: $isPresentingImageStylePicker) {
            StoryImageStylePickerSheet(appearance: appearance)
        }
        .onAppear {
            maxConcurrentImages = StoryImageRuntimeSettings.maxConcurrent()
        }
        .task(id: routeRevision) {
            let revision = routeRevision
            let fresh = await StoryIllustrationRouteSummary.load()
            guard !Task.isCancelled, revision == routeRevision, fresh != routes else { return }
            routes = fresh
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            routeRevision = UUID()
        }
        .accessibilityIdentifier("story.settings.illustrationSubpage")
    }
}

// MARK: - Shared Level-2 Subpage: 阅读表现与排版

@MainActor
struct StoryHapticSettingsRow: View {
    let appearance: LibraryAppearance
    @AppStorage(StoryHaptics.enabledKey) private var enabled = true
    var body: some View {
        Toggle(isOn: $enabled) {
            HStack(spacing: 12) {
                StorySettingIcon(name: "hand.tap", appearance: appearance)
                Text("触觉反馈").font(.callout.weight(.medium))
            }
        }
            .tint(appearance.accent).padding(.horizontal, 14).frame(minHeight: 56)
            .accessibilityIdentifier("story.settings.haptics")
    }
}

@MainActor
struct StoryReadingDisplaySubpage: View {
    let appearance: LibraryAppearance
    var onOpenVisualStyle: (() -> Void)? = nil
    var isImmersiveReading: Bool? = nil
    var onToggleImmersive: (() -> Void)? = nil
    var themeLabel: String = "调整"

    @AppStorage(StoryTurnFoldPolicy.storageKey) private var foldRecentTurns = StoryTurnFoldPolicy.defaultLimit
    @State private var showCustomFoldControl = false
    @AppStorage(StoryNewProseScrollPolicy.storageKey) private var newProseLandingRaw = StoryNewProseScrollPolicy.defaultMode.rawValue
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue
    @AppStorage("story.reading.dialogueLayering") private var dialogueLayeringEnabled = true
    @AppStorage("story.showThinkingChain") private var showThinkingChain = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if onOpenVisualStyle != nil || (isImmersiveReading != nil && onToggleImmersive != nil) {
                    StoryConfigGroupCard(title: "画面主题与阅读模式", appearance: appearance) {
                        VStack(spacing: 0) {
                            if let onOpenVisualStyle {
                                Button(action: onOpenVisualStyle) {
                                    StoryConfigActionRow(
                                        appearance: appearance,
                                        icon: "wand.and.stars",
                                        title: "排版字体与视觉风格",
                                        subtitle: "字体字号 · 行距段距 · 色板氛围",
                                        badgeText: themeLabel,
                                        isHighlighted: false
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.settings.visualStyle")
                            }

                            if onOpenVisualStyle != nil && isImmersiveReading != nil && onToggleImmersive != nil {
                                StoryConfigRowDivider(appearance: appearance)
                            }

                            if let isImmersive = isImmersiveReading, let onToggleImmersive {
                                Button(action: onToggleImmersive) {
                                    StoryConfigActionRow(
                                        appearance: appearance,
                                        icon: isImmersive ? "rectangle.compress.vertical" : "text.book.closed",
                                        title: isImmersive ? "退出专注阅读" : "专注阅读模式",
                                        subtitle: isImmersive ? "恢复底部行动栏与顶栏" : "收起外围控件，沉浸阅读正文",
                                        badgeText: isImmersive ? "已开启" : "未开启",
                                        isHighlighted: isImmersive
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.settings.immersiveReading")
                            }
                        }
                    }
                }

                StoryConfigGroupCard(title: "版面留白与层级", appearance: appearance) {
                    VStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                StorySettingIcon(name: "text.alignleft", appearance: appearance)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("阅读留白与行距")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(appearance.foreground)
                                    Text("调节正文左右边距、行距与段距，默认「舒适」更耐读")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            StoryFittingRow(spacing: 6) {
                                ForEach(StoryReadingDensity.allCases, id: \.rawValue) { density in
                                    let selected = StoryReadingDensity.resolved(from: readingDensityRaw) == density
                                    StorySettingChoice(title: density.displayName, selected: selected, appearance: appearance) {
                                        StoryHaptics.selection()
                                        readingDensityRaw = density.rawValue
                                    }
                                    .accessibilityIdentifier("story.settings.readingDensity.\(density.rawValue)")
                                }
                            }
                        }
                        .padding(14)

                        StoryConfigRowDivider(appearance: appearance)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("新正文生成后定位").font(.subheadline.weight(.semibold))
                            let landing = StoryNewProseScrollPolicy.resolved(from: newProseLandingRaw)
                            StoryFittingRow(spacing: 6) {
                                ForEach(StoryNewProseScrollPolicy.Mode.allCases, id: \.rawValue) { mode in
                                    StorySettingChoice(title: mode.displayName, selected: landing == mode, appearance: appearance) {
                                        StoryHaptics.selection()
                                        newProseLandingRaw = mode.rawValue
                                    }
                                    .accessibilityIdentifier("story.settings.newProseLanding.\(mode.rawValue)")
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("新正文生成后定位")
                            .accessibilityIdentifier("story.settings.newProseLanding")
                            Text(landing.subtitle)
                                .font(.caption).foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        StoryConfigRowDivider(appearance: appearance)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("自动折叠旧幕正文与前端").font(.subheadline.weight(.semibold))
                            let current = StoryTurnFoldPolicy.normalizedLimit(foldRecentTurns)
                            let isCustom = current > 0 && !StoryTurnFoldPolicy.options.contains(current)
                            StoryFittingRow(spacing: 6) {
                                ForEach(StoryTurnFoldPolicy.options, id: \.self) { limit in
                                    StorySettingChoice(title: limit == 0 ? "不折叠" : "\(limit) 幕", selected: current == limit && !showCustomFoldControl, appearance: appearance) {
                                        showCustomFoldControl = false
                                        foldRecentTurns = limit
                                    }
                                }
                                StorySettingChoice(title: isCustom ? "自定义 \(current) 幕" : "自定义", selected: isCustom || showCustomFoldControl, appearance: appearance) {
                                    if current == 0 {
                                        foldRecentTurns = StoryTurnFoldPolicy.defaultLimit
                                    }
                                    showCustomFoldControl = true
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("保留最近几幕展开")
                            .accessibilityIdentifier("story.settings.foldRecentTurns")

                            if (isCustom || showCustomFoldControl) && current > 0 {
                                HStack(spacing: 10) {
                                    Text("自定义保留幕数")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(appearance.secondary)
                                    Spacer(minLength: 8)
                                    Button {
                                        foldRecentTurns = max(1, current - 1)
                                    } label: {
                                        Image(systemName: "minus")
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 30, height: 30)
                                            .background(appearance.surface, in: Circle())
                                            .overlay { Circle().strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.7) }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(current <= 1)
                                    .accessibilityLabel("减少保留幕数")
                                    .accessibilityIdentifier("story.settings.foldRecentTurns.minus")

                                    Text("\(current) 幕")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(appearance.foreground)
                                        .frame(minWidth: 44)
                                        .multilineTextAlignment(.center)
                                        .accessibilityIdentifier("story.settings.foldRecentTurns.value")

                                    Button {
                                        foldRecentTurns = current + 1
                                    } label: {
                                        Image(systemName: "plus")
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 30, height: 30)
                                            .background(appearance.surface, in: Circle())
                                            .overlay { Circle().strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.7) }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("增加保留幕数")
                                    .accessibilityIdentifier("story.settings.foldRecentTurns.plus")
                                }
                                .padding(.top, 2)
                            }

                            Text(current == 0
                                 ? "所有幕次与序幕保持展开。"
                                 : "最近 \(current) 幕保持展开，更早的幕次与序幕自动折叠。默认保留 \(StoryTurnFoldPolicy.defaultLimit) 幕，也可按需自定义。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        StoryConfigRowDivider(appearance: appearance)

                        HStack(spacing: 12) {
                            StorySettingIcon(name: "quote.bubble", appearance: appearance)
                            Toggle(isOn: $dialogueLayeringEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("台词与旁白视觉分层")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(appearance.foreground)
                                    Text("引号台词高亮醒目，旁白柔和退后，长段落更易扫读")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .tint(appearance.accent)
                            .accessibilityIdentifier("story.settings.dialogueLayering")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        StoryConfigRowDivider(appearance: appearance)

                        HStack(spacing: 12) {
                            StorySettingIcon(name: "brain.head.profile", appearance: appearance)
                            Toggle(isOn: $showThinkingChain) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("显示思维链（CoT）")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(appearance.foreground)
                                    Text("默认折叠隐藏，开启后自动展开模型思考过程")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .tint(appearance.accent)
                            .accessibilityIdentifier("story.settings.showThinkingChain")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .navigationTitle("阅读表现与排版")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.settings.readingDisplaySubpage")
    }
}
