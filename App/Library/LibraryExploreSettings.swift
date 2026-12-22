import SwiftUI

@MainActor
struct LibraryExploreContent: View {
    let appearance: LibraryAppearance
    let canOpenFeatures: Bool
    let onOpenFeature: (LibraryPlannedFeature) -> Void

    var body: some View {
        ZStack {
            StoryAtmosphereCanvas(appearance: appearance, pulseToken: 0)
                .opacity(appearance.isDarkSurface ? 0.72 : 0.58)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            YueJingBrandMark(tint: appearance.accent, sealTint: appearance.sealAccent, size: 22, animated: false)
                            Text("探索 · 万象书境")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent.opacity(0.84))
                        }
                        Text("你想从哪里开始？")
                            .font(.system(.title2, design: .serif).weight(.bold))
                            .foregroundStyle(appearance.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("从书架走进一段情节，或带着角色卡，开始一个全新的故事。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                    .id(LibrarySection.explore.topAnchor)

                    LibraryPlannedEntriesView(
                        appearance: appearance,
                        canOpenFeatures: canOpenFeatures,
                        features: LibraryPlannedFeature.modules,
                        onOpenFeature: onOpenFeature
                    )
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 6)
                .padding(.bottom, LibraryAppearance.contentBottomSpacing + 28)
            }
        }
        .foregroundStyle(appearance.foreground)
    }
}

@MainActor
struct LibrarySettingsContent<Options: View>: View {
    let appearance: LibraryAppearance
    let options: Options

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        YueJingBrandMark(tint: appearance.accent, sealTint: appearance.sealAccent, size: 22, animated: false)
                        Text("中枢 · 书阁调律")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent.opacity(0.84))
                    }
                    Text("书斋设置")
                        .font(.system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(appearance.foreground)
                        .accessibilityAddTraits(.isHeader)
                    Text("选择书架和剧场的外观，查看本机信息。")
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
                .id(LibrarySection.settings.topAnchor)

                options
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 6)
            .padding(.bottom, LibraryAppearance.contentBottomSpacing + 28)
        }
        .foregroundStyle(appearance.foreground)
    }
}

/// Guarded settings actions without another route owner.
@MainActor
struct LibraryManagementOptions: View {
    let appearance: LibraryAppearance
    let appAppearance: AppAppearance
    @Binding var developerMode: Bool
    let canChange: Bool
    let onAppearance: (AppAppearance) -> Void
    let onOpenFeature: (LibraryPlannedFeature) -> Void
    let onInformation: (LibraryInformationPage) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            readingTimeHeroBanner
            appearanceSection
            aboutSection
        }
    }

    private var readingTimeHeroBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(appearance.accentSoft)
                    .frame(width: 44, height: 44)
                Circle()
                    .strokeBorder(appearance.accent.opacity(0.38), style: StrokeStyle(lineWidth: 0.9, dash: [3, 4]))
                    .frame(width: 44, height: 44)
                Image(systemName: "hourglass")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(appearance.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("今日展卷记录")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                ReadingTimeSummary(scope: .today)
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }

            Spacer(minLength: 0)

            Circle()
                .fill(appearance.sealAccent)
                .frame(width: 7, height: 7)
                .shadow(color: appearance.sealAccent.opacity(0.55), radius: 3, x: 0, y: 0)
                .accessibilityHidden(true)
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [appearance.elevatedSurface, appearance.surface.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
        )
        .overlay {
            YueJingSpecularCardBorder(
                cornerRadius: LibraryAppearance.cardCornerRadius,
                appearance: appearance,
                accentTinted: true
            )
        }
        .shadow(color: appearance.cardShadow, radius: 10, x: 0, y: 4)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                sectionTitle("三境光影")
                Spacer(minLength: 8)
                Menu {
                    ForEach(AppAppearance.allCases, id: \.self) { option in
                        Button {
                            StoryHaptics.selection()
                            onAppearance(option)
                        } label: {
                            if option == appAppearance { Label("\(option.title) · 当前", systemImage: "checkmark") }
                            else { Text(option.title) }
                        }
                        .accessibilityLabel("App 外观，\(option.title)")
                        .accessibilityValue(option == appAppearance ? "当前" : "未选中")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(appAppearance.title)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 36)
                    .background(appearance.accentSoft, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .disabled(!canChange)
                .accessibilityLabel("App 外观")
                .accessibilityValue(appAppearance.title)
                .accessibilityHint("仅改变管理界面，不改变阅读背景")
                .accessibilityIdentifier("library.appAppearance")
            }

            Group {
                if dynamicType.isAccessibilitySize {
                    VStack(spacing: 10) {
                        ForEach(AppAppearance.allCases, id: \.self) { option in
                            appearanceCard(option)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(AppAppearance.allCases, id: \.self) { option in
                            appearanceCard(option)
                        }
                    }
                }
            }

            Text("外观仅改变书架与管理界面，阅读正文主题请在阅读设置中独立调节。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func appearanceCard(_ option: AppAppearance) -> some View {
        let previewStyle = AppVisualStyle(appearance: option, colorScheme: systemColorScheme)
        let selected = option == appAppearance
        return Button {
            if appAppearance != option {
                StoryHaptics.selection()
            }
            if reduceMotion {
                onAppearance(option)
            } else {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                    onAppearance(option)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                // Live miniature diorama of the celestial study palette
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(previewStyle.page)

                    Circle()
                        .fill(previewStyle.accent.opacity(previewStyle.isDarkSurface ? 0.28 : 0.16))
                        .frame(width: 46, height: 46)
                        .blur(radius: 8)
                        .offset(x: 42, y: -12)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(previewStyle.accent)
                                .frame(width: 14, height: 14)
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(previewStyle.foreground.opacity(0.78))
                                .frame(width: 30, height: 5)
                            Spacer(minLength: 0)
                            Circle()
                                .fill(previewStyle.sealAccent)
                                .frame(width: 5.5, height: 5.5)
                        }
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(previewStyle.elevatedSurface)
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(previewStyle.edge, lineWidth: 0.55)
                            }
                            .overlay(alignment: .leading) {
                                HStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(previewStyle.coverSurface)
                                        .frame(width: 12, height: 16)
                                    VStack(alignment: .leading, spacing: 3) {
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(previewStyle.foreground.opacity(0.70))
                                            .frame(width: 28, height: 3.5)
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(previewStyle.secondary.opacity(0.55))
                                            .frame(width: 18, height: 3)
                                    }
                                }
                                .padding(.horizontal, 5)
                            }
                            .frame(height: 28)
                    }
                    .padding(7)
                }
                .frame(height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(previewStyle.edge.opacity(0.85), lineWidth: 0.65)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(option.title)
                            .font(.subheadline.weight(selected ? .bold : .medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 0)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.subheadline)
                            .foregroundStyle(selected ? appearance.accent : appearance.secondary.opacity(0.45))
                            .accessibilityHidden(true)
                    }
                    Text(dynamicType.isAccessibilitySize ? option.subtitle
                         : option.subtitle.replacingOccurrences(of: " · ", with: "\n"))
                        .font(.caption2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(appearance.elevatedSurface.opacity(0.95), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.42 : 0.28))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        selected ? appearance.accent : appearance.edge.opacity(0.8),
                        lineWidth: selected ? 1.65 : 0.75
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: selected ? appearance.accent.opacity(appearance.isDarkSurface ? 0.22 : 0.12) : appearance.cardShadow, radius: selected ? 10 : 5, x: 0, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canChange)
        .opacity(canChange ? 1 : 0.45)
        .animation(reduceMotion ? nil : ReaderMotion.selectionFeedback, value: selected)
        .accessibilityLabel("外观主题，\(option.title)，\(option.subtitle)")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("library.appearance.option.\(option.rawValue)")
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("关于阅境")
            VStack(spacing: 0) {
                settingsActionRow(title: "开源许可", detail: "查看阅境使用的开源组件及许可", symbol: "doc.text") {
                    onInformation(.license)
                }
                .accessibilityIdentifier("library.about.license")
                rowDivider
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(appearance.subtleSurface)
                        Image(systemName: "info.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    }
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前版本")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Text(AppVersion.current.displayText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("app.version")
                rowDivider
                Toggle(isOn: $developerMode) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(developerMode ? appearance.sealSoft : appearance.subtleSurface)
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(developerMode ? appearance.sealAccent : appearance.secondary)
                        }
                        .frame(width: 34, height: 34)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("开发者模式")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(appearance.foreground)
                                if developerMode && !dynamicType.isAccessibilitySize {
                                    Text("已开启")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(appearance.sealAccent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(appearance.sealSoft, in: Capsule())
                                        .accessibilityHidden(true)
                                }
                            }
                            Text("在书架和阅读设置中显示本机诊断入口。")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .tint(appearance.sealAccent)
                .disabled(!canChange)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .accessibilityLabel("开发者模式")
                .accessibilityHint("在书架和阅读设置中显示诊断信息")
                .accessibilityIdentifier("library.developerMode")
                if developerMode {
                    rowDivider
                    settingsActionRow(
                        title: "流畅度与导入诊断",
                        detail: "按页面记录帧间隔，查看导入耗时",
                        symbol: "waveform.path.ecg",
                        iconTint: appearance.sealAccent,
                        iconFill: appearance.sealSoft,
                        badge: "仅本机"
                    ) {
                        onInformation(.diagnostics)
                    }
                    .accessibilityIdentifier("library.importDiagnostics")
                }
            }
            .background(appearance.elevatedSurface.opacity(0.95), in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                YueJingSpecularCardBorder(cornerRadius: LibraryAppearance.cardCornerRadius, appearance: appearance)
            }
            .shadow(color: appearance.cardShadow, radius: 8, x: 0, y: 3)

            // Studio colophon signature
            HStack(spacing: 12) {
                YueJingBrandMark(tint: appearance.accent, sealTint: appearance.sealAccent, size: 28, animated: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("阅境 · 浑仪书阁")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground.opacity(0.90))
                    Text("原文件只读保留 · 零云端追踪 · BYOK 自主可控")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(appearance.subtleSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private func settingsActionRow(
        title: String,
        detail: String,
        symbol: String,
        iconTint: Color? = nil,
        iconFill: Color? = nil,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let resolvedTint = iconTint ?? appearance.accent
        let resolvedFill = iconFill ?? appearance.accentSoft
        return Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(resolvedFill)
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(resolvedTint)
                }
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        if let badge, !dynamicType.isAccessibilitySize {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(resolvedTint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(resolvedFill, in: Capsule())
                                .accessibilityHidden(true)
                        }
                    }
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.65))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppControlButtonStyle(foreground: appearance.foreground, cornerRadius: 0))
        .disabled(!canChange)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.65))
            .frame(height: 0.5)
            .padding(.leading, 60)
            .accessibilityHidden(true)
    }

    private func sectionTitle(_ title: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(appearance.accent)
                .frame(width: 3.5, height: 16)
                .accessibilityHidden(true)
            Text(title)
                .font(LibraryAppearance.sectionTitleFont)
                .foregroundStyle(appearance.foreground)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

@MainActor
struct LibraryLicenseView: View {
    let appearance: LibraryAppearance

    // Immutable bundled resources, read on demand; never replaces or invents license text.
    static func bundledLicenseText() -> String {
        guard let grdbURL = Bundle.main.url(forResource: "GRDB-LICENSE", withExtension: "txt"),
              let grdb = try? String(contentsOf: grdbURL, encoding: .utf8), !grdb.isEmpty,
              let zipURL = Bundle.main.url(forResource: "ZIPFoundation-LICENSE", withExtension: "txt"),
              let zip = try? String(contentsOf: zipURL, encoding: .utf8), !zip.isEmpty else {
            return "许可文件读取失败。"
        }
        var text = "GRDB.swift · MIT\n\n" + grdb + "\n\n---\n\nZIPFoundation · MIT\n\n" + zip
        if let woff2URL = Bundle.main.url(forResource: "WOFF2-LICENSE", withExtension: "txt"),
           let woff2 = try? String(contentsOf: woff2URL, encoding: .utf8), !woff2.isEmpty {
            text += "\n\n---\n\nGoogle WOFF2 · MIT\n\n" + woff2
        }
        if let brotliURL = Bundle.main.url(forResource: "Brotli-LICENSE", withExtension: "txt"),
           let brotli = try? String(contentsOf: brotliURL, encoding: .utf8), !brotli.isEmpty {
            text += "\n\n---\n\nGoogle Brotli · MIT\n\n" + brotli
        }
        return text
    }

    private static let text: String = bundledLicenseText()

    var body: some View {
        ScrollView {
            NavigationLink {
                LibraryTavernLicenseView(appearance: appearance)
            } label: {
                HStack(spacing: 10) {
                    Label("剧场网页组件与版本", systemImage: "puzzlepiece.extension")
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
                }
                .foregroundStyle(appearance.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("library.license.story")
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            Text(Self.text)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                .overlay {
                    YueJingSpecularCardBorder(cornerRadius: LibraryAppearance.cardCornerRadius, appearance: appearance)
                }
                .padding(LibraryAppearance.horizontalInset)
        }
        .foregroundStyle(appearance.foreground)
        .background(appearance.page.ignoresSafeArea())
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
    }
}

/// The complete distribution notices stay in the bundle. Load them only on
/// this screen, not during library startup or when opening a story.
struct LibraryTavernNotices: Sendable {
    struct Entry: Identifiable, Sendable {
        let id: String
        let body: String
    }

    let preamble: String
    let entries: [Entry]

    static func load() async -> LibraryTavernNotices? {
        guard let url = Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let parts = text.components(separatedBy: "\n==== ")
        let entries = parts.dropFirst().compactMap { section -> Entry? in
            guard let boundary = section.range(of: " ====\n") else { return nil }
            let name = String(section[..<boundary.lowerBound])
            let content = String(section[boundary.upperBound...])
            guard !name.isEmpty, !content.isEmpty else { return nil }
            return Entry(id: name, body: content)
        }
        guard !entries.isEmpty, entries.count == parts.count - 1, Set(entries.map(\.id)).count == entries.count
        else { return nil }
        return .init(preamble: parts[0], entries: entries)
    }
}

@MainActor
private struct LibraryTavernLicenseView: View {
    let appearance: LibraryAppearance
    @State private var notices: LibraryTavernNotices?
    @State private var failed = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let notices {
                    Text(notices.preamble)
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                    ForEach(notices.entries) { entry in
                        DisclosureGroup {
                            Text(entry.body)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text(entry.id)
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .padding(.horizontal, 14)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius))
                    }
                } else if failed {
                    Text("许可文件读取失败。")
                } else {
                    ProgressView("正在读取组件许可")
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
        }
        .tint(appearance.accent)
        .foregroundStyle(appearance.foreground)
        .background(appearance.page.ignoresSafeArea())
        .navigationTitle("剧场网页组件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .task {
            guard notices == nil else { return }
            let result = await LibraryTavernNotices.load()
            if Task.isCancelled { return }
            notices = result
            failed = result == nil
        }
    }
}
