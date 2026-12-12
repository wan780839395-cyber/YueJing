import CoreText
import Foundation
import ReaderDomain
import SwiftUI
import UIKit

/// Shared main-actor observable typography state for AI Story theater reading.
/// Persists through `StoryTypographyStore`, registers any imported TTF/OTF font
/// from `EPUBUserFontStore` on demand via CoreText, and keeps preset HTML cards
/// untouched when `followPresetHTMLFont == true`.
@MainActor
final class StoryTypographyObservableStore: ObservableObject {
    static let shared = StoryTypographyObservableStore()

    @Published private(set) var settings: StoryReadingTypography
    @Published private(set) var importedFonts: [EPUBUserFont] = []
    @Published private(set) var resolvedCustomPostScriptName: String?

    private var registeredPostScriptByID: [String: String] = [:]
    private var loadTask: Task<Void, Never>?

    private init() {
        self.settings = StoryTypographyStore.load()
        refreshImportedFonts()
    }

    func reload() {
        let loaded = StoryTypographyStore.load()
        if loaded != settings {
            settings = loaded
        }
        refreshImportedFonts()
    }

    func update(_ mutate: (inout StoryReadingTypography) -> Void) {
        var next = settings
        mutate(&next)
        let validated = next.validated
        settings = validated
        StoryTypographyStore.save(validated)
        if validated.fontFamily == .customImported {
            resolveCustomFontIfNeeded(id: validated.customFontID)
        } else {
            resolvedCustomPostScriptName = nil
        }
    }

    func reset() {
        StoryTypographyStore.reset()
        settings = .default
        resolvedCustomPostScriptName = nil
    }

    func refreshImportedFonts() {
        let targetID = settings.fontFamily == .customImported ? settings.customFontID : nil
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let list = (try? await EPUBUserFontStore.shared.list()) ?? []
            guard !Task.isCancelled else { return }
            self.importedFonts = list
            if let targetID {
                self.resolveCustomFontIfNeeded(id: targetID)
            } else {
                self.resolvedCustomPostScriptName = nil
            }
        }
    }

    private func resolveCustomFontIfNeeded(id: String?) {
        guard let id, !id.isEmpty else {
            resolvedCustomPostScriptName = nil
            return
        }
        if let cached = registeredPostScriptByID[id] {
            resolvedCustomPostScriptName = cached
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let bytes = try? await EPUBUserFontStore.shared.data(for: id),
                  !Task.isCancelled else {
                if self.settings.customFontID == id {
                    self.resolvedCustomPostScriptName = nil
                }
                return
            }
            if let psName = Self.registerFontIfNeeded(bytes: bytes) {
                self.registeredPostScriptByID[id] = psName
                if self.settings.fontFamily == .customImported && self.settings.customFontID == id {
                    self.resolvedCustomPostScriptName = psName
                }
            }
        }
    }

    nonisolated private static func registerFontIfNeeded(bytes: Data) -> String? {
        guard let provider = CGDataProvider(data: bytes as CFData),
              let cgFont = CGFont(provider),
              let psName = cgFont.postScriptName as String? else {
            return nil
        }
        if UIFont(name: psName, size: 17) != nil {
            return psName
        }
        var err: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterGraphicsFont(cgFont, &err)
        if ok || UIFont(name: psName, size: 17) != nil {
            return psName
        }
        return nil
    }
}

/// Prefer the natural row width; let the same labels and actions wrap on separate lines when needed.
@MainActor
struct StoryFittingRow<Content: View>: View {
    let spacing: CGFloat
    let stackedSpacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 8, stackedSpacing: CGFloat = 6, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.stackedSpacing = stackedSpacing
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) { content }
            VStack(alignment: .leading, spacing: stackedSpacing) { content }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Story Typography Customization Section (Reusable in Visual Style Sheet & Settings)

@MainActor
struct StoryTypographySettingsSection: View {
    let appearance: LibraryAppearance
    @ObservedObject var store: StoryTypographyObservableStore

    private var settings: StoryReadingTypography {
        store.settings
    }

    private var previewStyle: StoryResolvedStyle {
        StoryResolvedStyle.resolve(
            recipe: .standard,
            base: appearance,
            readingTypography: settings,
            customFontName: store.resolvedCustomPostScriptName
        )
    }

    private var systemFontChoices: [(StoryFontFamilyOption, String)] {
        [
            (.followStyle, "跟随主题"),
            (.systemSerif, "书卷宋体"),
            (.systemSans, "现代黑体"),
            (.systemRounded, "柔和圆体"),
            (.kaiti, "典雅楷体")
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StoryFittingRow(stackedSpacing: 4) {
                HStack(spacing: 10) {
                    sectionIcon("textformat.size", fallback: "textformat")
                    Text("正文排版与字体")
                        .font(LibraryAppearance.sectionTitleFont)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !settings.isDefault {
                    Button {
                        StoryHaptics.selection()
                        store.reset()
                    } label: {
                        Text("还原默认")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("story.typography.reset")
                }
            }

            fontFamilyPickerBlock

            if !store.importedFonts.isEmpty {
                importedFontsBlock
            }

            livePreviewCard
            slidersBlock

            presetHTMLCompatibilityToggle
        }
        .onAppear {
            store.reload()
        }
    }

    private var livePreviewCard: some View {
        VStack(alignment: .leading, spacing: CGFloat(settings.paragraphSpacing)) {
            Text("烛火轻轻晃了一下，窗外雨声渐密。")
                .font(previewStyle.proseFont)
                .lineSpacing(previewStyle.proseLineSpacing)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)

            Text("他指尖停在剑柄上，心中暗忖：这一步若踏出去，便再无回头路。")
                .font(previewStyle.innerThoughtFont)
                .lineSpacing(previewStyle.proseLineSpacing)
                .foregroundStyle(previewStyle.innerThoughtColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.typography.preview")
    }

    private var fontFamilyPickerBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("正文字体")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(systemFontChoices, id: \.0) { option, title in
                        let selected = settings.fontFamily == option
                        Button {
                            StoryHaptics.selection()
                            store.update {
                                $0.fontFamily = option
                                if option != .customImported {
                                    $0.customFontID = nil
                                }
                            }
                        } label: {
                            Text(title)
                                .font(.caption.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(minHeight: 34)
                                .background(
                                    selected ? appearance.accentSoft : appearance.surface,
                                    in: Capsule()
                                )
                                .overlay {
                                    Capsule()
                                        .strokeBorder(
                                            selected ? appearance.accent : appearance.edge.opacity(0.75),
                                            lineWidth: selected ? 1.1 : 0.75
                                        )
                                        .allowsHitTesting(false)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.typography.font.\(option.rawValue)")
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private var importedFontsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已导入自定义字体（与阅读字体库共享）")
                .font(.caption2.weight(.medium))
                .foregroundStyle(appearance.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.importedFonts) { font in
                        let selected = settings.fontFamily == .customImported && settings.customFontID == font.id
                        Button {
                            StoryHaptics.selection()
                            store.update {
                                $0.fontFamily = .customImported
                                $0.customFontID = font.id
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "textformat")
                                    .font(.caption2)
                                    .accessibilityHidden(true)
                                Text(font.displayName)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 34)
                            .background(
                                selected ? appearance.accentSoft : appearance.surface,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        selected ? appearance.accent : appearance.edge.opacity(0.75),
                                        lineWidth: selected ? 1.1 : 0.75
                                    )
                                    .allowsHitTesting(false)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private var slidersBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepperSliderRow(
                title: "字号",
                valueText: "\(Int(settings.fontSize.rounded())) pt",
                value: Binding(
                    get: { settings.fontSize },
                    set: { next in store.update { $0.fontSize = next } }
                ),
                range: 13...30,
                step: 1,
                idPrefix: "story.typography.fontSize"
            )

            stepperSliderRow(
                title: "行距",
                valueText: "\(Int(settings.lineSpacing.rounded())) pt",
                value: Binding(
                    get: { settings.lineSpacing },
                    set: { next in store.update { $0.lineSpacing = next } }
                ),
                range: 2...20,
                step: 1,
                idPrefix: "story.typography.lineSpacing"
            )

            stepperSliderRow(
                title: "段距",
                valueText: "\(Int(settings.paragraphSpacing.rounded())) pt",
                value: Binding(
                    get: { settings.paragraphSpacing },
                    set: { next in store.update { $0.paragraphSpacing = next } }
                ),
                range: 6...28,
                step: 1,
                idPrefix: "story.typography.paragraphSpacing"
            )
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func stepperSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        idPrefix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            StoryFittingRow(stackedSpacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(valueText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(appearance.accent)
            }
            HStack(spacing: 10) {
                Button {
                    let next = max(range.lowerBound, value.wrappedValue - step)
                    value.wrappedValue = next
                    StoryHaptics.selection()
                } label: {
                    Image(systemName: "minus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .frame(width: 32, height: 32)
                        .background(appearance.subtleSurface, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(value.wrappedValue <= range.lowerBound)
                .accessibilityLabel("减小\(title)")
                .accessibilityIdentifier("\(idPrefix).dec")

                Slider(value: value, in: range, step: step)
                    .tint(appearance.accent)
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
                    .accessibilityIdentifier("\(idPrefix).slider")

                Button {
                    let next = min(range.upperBound, value.wrappedValue + step)
                    value.wrappedValue = next
                    StoryHaptics.selection()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .frame(width: 32, height: 32)
                        .background(appearance.subtleSurface, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(value.wrappedValue >= range.upperBound)
                .accessibilityLabel("增大\(title)")
                .accessibilityIdentifier("\(idPrefix).inc")
            }
        }
    }

    private func sectionIcon(_ symbol: String, fallback: String) -> some View {
        Image(systemName: StorySafeSymbol.resolved(symbol, fallback: fallback))
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(appearance.accent)
            .frame(width: 32, height: 32)
            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }

    private var presetHTMLCompatibilityToggle: some View {
        HStack(spacing: 12) {
            sectionIcon("rectangle.3.group", fallback: "rectangle")
            Toggle(isOn: Binding(
                get: { settings.followPresetHTMLFont },
                set: { next in store.update { $0.followPresetHTMLFont = next } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留预设前端卡片原有字体")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text("开启时仅调整故事正文排版，不覆盖酒馆预设与 HTML 卡片自带样式")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.typography.followPresetHTML")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}
