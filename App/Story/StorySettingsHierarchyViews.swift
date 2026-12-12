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
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.65)
                        .allowsHitTesting(false)
                }
        }
    }
}

@MainActor
struct StoryConfigActionRow: View {
    let appearance: LibraryAppearance
    let icon: String
    let title: String
    let subtitle: String
    let badgeText: String
    let isHighlighted: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(appearance.accent)
                .frame(width: 30, height: 30)
                .background(
                    appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.9 : 0.85),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(appearance.accent.opacity(0.18), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if !badgeText.isEmpty {
                HStack(spacing: 4) {
                    if isHighlighted {
                        Circle()
                            .fill(appearance.accent)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                    }
                    Text(badgeText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(isHighlighted ? appearance.accent : appearance.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isHighlighted ? appearance.accentSoft : appearance.subtleSurface,
                    in: Capsule()
                )
            }

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.secondary.opacity(0.6))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
        .contentShape(Rectangle())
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
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("直接用「\(displayName)」开局")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(hasFirstMessage ? "将带入角色卡首条开场白（first_mes）" : "将按角色卡设定创建新故事")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
            Spacer(minLength: 8)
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
                    Text(isStarting ? "建局中…" : "用此角色卡直接开局")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(primaryButtonForeground)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(appearance.accent, in: Capsule())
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
    @State private var inlineModel: String?
    @State private var directorModel: String?
    @State private var imageModel: String?
    @State private var isPresentingImageStylePicker = false

    private func refreshRoutes() {
        if StoryFeatureModelRouting.profileID(for: .illustrationDirector) != nil {
            directorModel = StoryModelVault.resolveFeatureConfiguration(for: .illustrationDirector).map { "专用 · \($0.model)" }
        } else if let summary = try? StoryModelVault.loadSummaryConfiguration() {
            directorModel = "摘要 · \(summary.model)"
        } else if followChat, let chat = try? StoryModelVault.load() {
            directorModel = "主对话 · \(chat.model)"
        } else {
            directorModel = nil
        }
        inlineModel = (try? StoryModelVault.load())?.model
        imageModel = (try? StoryImageModelVault.load())?.model
    }

    private var directorRoute: String {
        switch StoryInlineImageGuidance.Mode(rawValue: mode) {
        case .directorAPI: return directorModel ?? "未配置导演模型"
        case .inline: return inlineModel.map { "主对话直出 · \($0)" } ?? "未配置主对话模型"
        case .off, nil: return "未开启镜头提炼，仍可手动配图"
        }
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white
    }

    var body: some View {
        let activeStyle = imageStyleStore.selectedPreset
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StoryConfigGroupCard(title: "从文字到画面", appearance: appearance) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: Binding(
                            get: { mode == StoryInlineImageGuidance.Mode.directorAPI.rawValue && automaticDirection },
                            set: { automaticDirection = $0 }
                        )) {
                            Label("① 导演提炼镜头", systemImage: "viewfinder")
                                .font(.subheadline.weight(.semibold))
                        }
                        .disabled(mode != StoryInlineImageGuidance.Mode.directorAPI.rawValue)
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
                            Label("② 自动绘制画面", systemImage: "photo.artframe")
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityIdentifier("story.settings.autoGenerateImages")
                        Text(imageModel.map { "生图 · \($0)" } ?? "未配置生图模型")
                            .font(.caption).foregroundStyle(appearance.secondary)
                        if !autoGenerateImages {
                            Text("只显示已缓存的画面；新镜头需手动生成。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                        }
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
                            HStack(spacing: 6) {
                                Text("同时绘制上限")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(appearance.foreground)
                                Spacer(minLength: 4)
                                Text("最多 \(maxConcurrentImages) 张并发")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(appearance.secondary)
                            }
                            HStack(spacing: 6) {
                                ForEach(1...4, id: \.self) { count in
                                    let selected = maxConcurrentImages == count
                                    Button {
                                        StoryHaptics.selection()
                                        maxConcurrentImages = count
                                        StoryImageRuntimeSettings.setMaxConcurrent(count)
                                    } label: {
                                        Text("\(count) 张")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                            .frame(maxWidth: .infinity, minHeight: 32)
                                            .background(
                                                selected ? appearance.accent : appearance.subtleSurface,
                                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.plain)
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
            refreshRoutes()
            imageStyleStore.reload()
            maxConcurrentImages = StoryImageRuntimeSettings.maxConcurrent()
        }
        .onChange(of: followChat) { _ in refreshRoutes() }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in refreshRoutes() }
        .accessibilityIdentifier("story.settings.illustrationSubpage")
    }
}

// MARK: - Shared Level-2 Subpage: 阅读表现与排版

@MainActor
struct StoryReadingDisplaySubpage: View {
    let appearance: LibraryAppearance
    var onOpenVisualStyle: (() -> Void)? = nil
    var isImmersiveReading: Bool? = nil
    var onToggleImmersive: (() -> Void)? = nil

    @AppStorage(StoryTurnFoldPolicy.storageKey) private var foldRecentTurns = StoryTurnFoldPolicy.defaultLimit
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue
    @AppStorage("story.reading.dialogueLayering") private var dialogueLayeringEnabled = true
    @AppStorage("story.showThinkingChain") private var showThinkingChain = false

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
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
                                        badgeText: "调整",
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
                                Image(systemName: "text.alignleft")
                                    .font(.footnote.weight(.semibold))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(appearance.accent)
                                    .frame(width: 30, height: 30)
                                    .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                            .strokeBorder(appearance.accent.opacity(0.18), lineWidth: 0.5)
                                    }
                                    .accessibilityHidden(true)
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
                            HStack(spacing: 6) {
                                ForEach(StoryReadingDensity.allCases, id: \.rawValue) { density in
                                    let selected = StoryReadingDensity.resolved(from: readingDensityRaw) == density
                                    Button {
                                        StoryHaptics.selection()
                                        readingDensityRaw = density.rawValue
                                    } label: {
                                        Text(density == .comfortable ? "\(density.displayName)（默认）" : density.displayName)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                            .frame(maxWidth: .infinity, minHeight: 32)
                                            .background(
                                                selected ? appearance.accent : appearance.subtleSurface,
                                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                    .accessibilityIdentifier("story.settings.readingDensity.\(density.rawValue)")
                                }
                            }
                        }
                        .padding(14)

                        StoryConfigRowDivider(appearance: appearance)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("自动折叠旧幕正文与前端").font(.subheadline.weight(.semibold))
                            Picker("保留最近几幕展开", selection: Binding(get: { StoryTurnFoldPolicy.normalizedLimit(foldRecentTurns) }, set: { foldRecentTurns = $0 })) {
                                ForEach(StoryTurnFoldPolicy.options, id: \.self) { limit in
                                    Text(limit == 0 ? "不折叠" : (limit == 5 ? "5 幕（默认）" : "\(limit) 幕")).tag(limit)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("story.settings.foldRecentTurns")
                        }
                        .padding(14)
                        StoryConfigRowDivider(appearance: appearance)

                        HStack(spacing: 12) {
                            Image(systemName: "quote.bubble")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(appearance.accent)
                                .frame(width: 32, height: 32)
                                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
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
                            Image(systemName: "brain.head.profile")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(appearance.accent)
                                .frame(width: 32, height: 32)
                                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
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
