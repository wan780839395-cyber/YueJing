import Foundation
import ReaderDomain
import SwiftUI

// MARK: - Observable Store Wrapper over ReaderDomain.StoryImageStyleStore

@MainActor
final class StoryImageStyleObservableStore: ObservableObject {
    static let shared = StoryImageStyleObservableStore(defaults: .standard)

    private struct Snapshot: Equatable {
        let presets: [StoryImageStylePreset]
        let selected: StoryImageStylePreset

        init(defaults: UserDefaults) {
            let list = StoryImageStyleStore.allPresets(defaults: defaults)
            let id = defaults.string(forKey: StoryImageStyleStore.selectedStyleIDKey)
            presets = list
            selected = list.first { $0.id == id } ?? StoryImageStylePreset.builtInPresets[0]
        }
    }

    private let defaults: UserDefaults
    @Published private var snapshot: Snapshot

    init(defaults: UserDefaults) {
        self.defaults = defaults
        snapshot = Snapshot(defaults: defaults)
    }

    var presets: [StoryImageStylePreset] { snapshot.presets }
    var selectedStyleID: String { snapshot.selected.id }

    var builtInPresets: [StoryImageStylePreset] {
        presets.filter(\.isBuiltIn)
    }

    var customPresets: [StoryImageStylePreset] {
        presets.filter { !$0.isBuiltIn }
    }

    var selectedPreset: StoryImageStylePreset {
        snapshot.selected
    }

    func preset(for id: String?) -> StoryImageStylePreset {
        guard let id, !id.isEmpty else { return selectedPreset }
        return presets.first { $0.id == id } ?? selectedPreset
    }

    func reload() {
        // Readers and inline image cards share this object with the settings sheets.
        let next = Snapshot(defaults: defaults)
        if next != snapshot { snapshot = next }
    }

    func select(id: String) {
        StoryImageStyleStore.selectStyle(id: id, defaults: defaults)
        reload()
    }

    func saveCustom(_ preset: StoryImageStylePreset, selectImmediately: Bool = false) {
        StoryImageStyleStore.saveCustomPreset(preset, defaults: defaults)
        if selectImmediately {
            StoryImageStyleStore.selectStyle(id: preset.id, defaults: defaults)
        }
        reload()
    }

    func deleteCustom(id: String) {
        StoryImageStyleStore.deleteCustomPreset(id: id, defaults: defaults)
        reload()
    }

    /// Detects if a stored gallery prompt already begins with a known style's tokens
    /// so switching styles cleanly replaces the old style tokens without stacking duplicates.
    static func splitExistingPrompt(
        _ rawPrompt: String,
        presets: [StoryImageStylePreset]
    ) -> (styleID: String, basePrompt: String) {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("default", "") }

        let candidates = presets
            .compactMap { preset -> (id: String, tokens: String)? in
                let tokens = preset.promptTokens.trimmingCharacters(in: .whitespacesAndNewlines)
                return tokens.isEmpty ? nil : (preset.id, tokens)
            }
            .sorted { $0.tokens.count > $1.tokens.count }

        for candidate in candidates {
            if let range = trimmed.range(
                of: candidate.tokens,
                options: [.anchored, .caseInsensitive]
            ) {
                var remainder = String(trimmed[range.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                while remainder.hasPrefix(",") || remainder.hasPrefix("，") {
                    remainder.removeFirst()
                    remainder = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return (candidate.id, remainder)
            }
        }
        return ("default", trimmed)
    }
}

// MARK: - Swatch & Icon Metadata

enum StoryImageStyleVisualMeta {
    struct Swatch {
        let icon: String
        let startColor: Color
        let endColor: Color
    }

    static func swatch(for preset: StoryImageStylePreset, fallbackAccent: Color) -> Swatch {
        switch preset.id {
        case "default":
            return Swatch(
                icon: "sparkles",
                startColor: fallbackAccent.opacity(0.85),
                endColor: fallbackAccent.opacity(0.42)
            )
        case "anime-cel":
            return Swatch(
                icon: "wand.and.stars",
                startColor: Color(red: 0.34, green: 0.64, blue: 0.96),
                endColor: Color(red: 0.96, green: 0.50, blue: 0.68)
            )
        case "painterly-fantasy":
            return Swatch(
                icon: "paintbrush.pointed",
                startColor: Color(red: 0.86, green: 0.56, blue: 0.24),
                endColor: Color(red: 0.48, green: 0.28, blue: 0.66)
            )
        case "guofeng-ink":
            return Swatch(
                icon: "wind",
                startColor: Color(red: 0.16, green: 0.44, blue: 0.46),
                endColor: Color(red: 0.78, green: 0.64, blue: 0.36)
            )
        case "cinematic-live":
            return Swatch(
                icon: "film",
                startColor: Color(red: 0.22, green: 0.36, blue: 0.48),
                endColor: Color(red: 0.84, green: 0.54, blue: 0.30)
            )
        case "watercolor-ln":
            return Swatch(
                icon: "drop",
                startColor: Color(red: 0.48, green: 0.78, blue: 0.72),
                endColor: Color(red: 0.94, green: 0.74, blue: 0.56)
            )
        case "gothic-oil":
            return Swatch(
                icon: "flame",
                startColor: Color(red: 0.56, green: 0.18, blue: 0.24),
                endColor: Color(red: 0.76, green: 0.58, blue: 0.32)
            )
        case "cyberpunk-neon":
            return Swatch(
                icon: "bolt",
                startColor: Color(red: 0.16, green: 0.84, blue: 0.96),
                endColor: Color(red: 0.92, green: 0.26, blue: 0.72)
            )
        case "retro-film":
            return Swatch(
                icon: "camera.aperture",
                startColor: Color(red: 0.82, green: 0.48, blue: 0.32),
                endColor: Color(red: 0.42, green: 0.58, blue: 0.52)
            )
        case "guofeng-paint":
            return Swatch(icon: "paintbrush.fill", startColor: Color(red: 0.16, green: 0.42, blue: 0.37),
                          endColor: Color(red: 0.87, green: 0.57, blue: 0.27))
        case "anime-drawn":
            return Swatch(icon: "pencil.tip", startColor: Color(red: 0.66, green: 0.53, blue: 0.86),
                          endColor: Color(red: 0.43, green: 0.75, blue: 0.96))
        case "korean-illustration":
            return Swatch(icon: "sparkles", startColor: Color(red: 0.86, green: 0.50, blue: 0.59),
                          endColor: Color(red: 0.60, green: 0.58, blue: 0.85))
        case "oil-classic":
            return Swatch(icon: "paintpalette", startColor: Color(red: 0.43, green: 0.29, blue: 0.20),
                          endColor: Color(red: 0.82, green: 0.63, blue: 0.34))
        case "style-reference":
            return Swatch(icon: "photo.on.rectangle", startColor: fallbackAccent,
                          endColor: Color(red: 0.44, green: 0.48, blue: 0.72))
        case "nextgen-3d-cg":
            return Swatch(
                icon: "cube.transparent",
                startColor: Color(red: 0.24, green: 0.46, blue: 0.72),
                endColor: Color(red: 0.88, green: 0.68, blue: 0.38)
            )
        default:
            return Swatch(
                icon: "paintpalette",
                startColor: fallbackAccent,
                endColor: fallbackAccent.opacity(0.55)
            )
        }
    }
}

// MARK: - Compact Inline Style Strip (Used in Inline Image Cards & Gallery Detail)

@MainActor
struct StoryImageStyleStrip: View {
    let selectedStyleID: String
    let foreground: Color
    let secondary: Color
    let accent: Color
    let accentSoft: Color
    let surface: Color
    let edge: Color
    let isDark: Bool
    var disabled: Bool = false
    let onSelect: (StoryImageStylePreset) -> Void
    let onManage: () -> Void

    @ObservedObject private var store = StoryImageStyleObservableStore.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.presets) { preset in
                    let isSelected = preset.id == selectedStyleID
                    let swatch = StoryImageStyleVisualMeta.swatch(for: preset, fallbackAccent: accent)
                    Button {
                        StoryHaptics.selection()
                        onSelect(preset)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [swatch.startColor, swatch.endColor],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)

                            Text(preset.name)
                                .font(.caption2.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? accent : foreground.opacity(0.86))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minHeight: 28)
                        .background(
                            isSelected ? accentSoft : surface.opacity(isDark ? 0.72 : 0.9),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    isSelected ? accent.opacity(0.7) : edge.opacity(0.55),
                                    lineWidth: isSelected ? 0.95 : 0.6
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("story.imageStyle.chip.\(preset.id)")
                }

                Button {
                    StoryHaptics.selection()
                    onManage()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 9.5, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("管理画风")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minHeight: 28)
                    .background(surface.opacity(isDark ? 0.55 : 0.78), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(edge.opacity(0.55), lineWidth: 0.6)
                            .allowsHitTesting(false)
                    }
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityIdentifier("story.imageStyle.manage")
            }
            .padding(.vertical, 1)
        }
        .opacity(disabled ? 0.55 : 1)
    }
}

// MARK: - Full Image Style Picker & Custom Preset Manager Sheet

@MainActor
struct StoryImageStylePickerSheet: View {
    enum SelectionMode {
        /// Picks and persists the global default style in `StoryImageStyleStore`.
        case globalDefault
        /// Picks a style for a specific card/image without forcing global change, while still managing custom presets.
        case localOverride(selectedID: String, onPick: (StoryImageStylePreset) -> Void)
    }

    let appearance: LibraryAppearance
    var mode: SelectionMode = .globalDefault

    @ObservedObject private var store = StoryImageStyleObservableStore.shared
    @State private var localSelectedID: String?
    @State private var editorTarget: EditorTarget?
    @State private var pendingDeletePreset: StoryImageStylePreset?
    @Environment(\.dismiss) private var dismiss

    private enum EditorTarget: Identifiable {
        case create
        case edit(StoryImageStylePreset)

        var id: String {
            switch self {
            case .create: return "create"
            case .edit(let preset): return preset.id
            }
        }
    }

    private var activeStyleID: String {
        switch mode {
        case .globalDefault:
            return store.selectedStyleID
        case .localOverride(let initialID, _):
            return localSelectedID ?? initialID
        }
    }

    private var activePreset: StoryImageStylePreset {
        store.preset(for: activeStyleID)
    }

    private var isLocalMode: Bool {
        if case .localOverride = mode { return true }
        return false
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    activeSummaryCard
                    builtInPresetsSection
                    customPresetsSection
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle(isLocalMode ? "选择本图画风" : "默认生图画风")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .accessibilityIdentifier("story.imageStyle.close")
                }
            }
        }
        .storySheetChrome(appearance)
        .sheet(item: $editorTarget) { target in
            StoryImageStyleEditorSheet(
                appearance: appearance,
                existingPreset: {
                    if case .edit(let preset) = target { return preset }
                    return nil
                }()
            ) { saved, setAsDefault in
                store.saveCustom(saved, selectImmediately: setAsDefault || !isLocalMode)
                if case .localOverride(_, let onPick) = mode {
                    localSelectedID = saved.id
                    onPick(saved)
                }
            }
        }
        .confirmationDialog(
            "删除自定义画风？",
            isPresented: Binding(
                get: { pendingDeletePreset != nil },
                set: { if !$0 { pendingDeletePreset = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeletePreset {
                Button("删除「\(target.name)」", role: .destructive) {
                    store.deleteCustom(id: target.id)
                    if localSelectedID == target.id {
                        localSelectedID = "default"
                        if case .localOverride(_, let onPick) = mode {
                            onPick(store.preset(for: "default"))
                        }
                    }
                    pendingDeletePreset = nil
                }
            }
            Button("取消", role: .cancel) {
                pendingDeletePreset = nil
            }
        } message: {
            Text("删除后无法恢复；若当前正在使用该画风，将自动切回「跟随剧情」。")
        }
        .onAppear {
            store.reload()
        }
        .accessibilityIdentifier("story.imageStyle.sheet")
    }

    private var activeSummaryCard: some View {
        let preset = activePreset
        let swatch = StoryImageStyleVisualMeta.swatch(for: preset, fallbackAccent: appearance.accent)
        let tokens = preset.promptTokens.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [swatch.startColor, swatch.endColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: swatch.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(isLocalMode ? "当前选中画风" : "当前默认画风")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                        if !preset.isBuiltIn {
                            Text("自定义")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(appearance.sealAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(appearance.sealSoft, in: Capsule())
                        }
                    }
                    Text(preset.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                }

                Spacer(minLength: 4)

                if isLocalMode && preset.id != store.selectedStyleID {
                    Button {
                        StoryHaptics.selection()
                        store.select(id: preset.id)
                    } label: {
                        Text("设为默认")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !preset.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(preset.subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("附加提示词前缀")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Text(tokens.isEmpty ? "不附加画风关键词，完全跟随剧情画面描述。" : tokens)
                    .font(tokens.isEmpty ? .caption : .caption2.monospaced())
                    .foregroundStyle(tokens.isEmpty ? appearance.secondary : appearance.foreground.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.accent.opacity(0.32), lineWidth: 0.85)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.imageStyle.activeSummary")
    }

    private var builtInPresetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(appearance.accent)
                    .frame(width: 3, height: 14)
                    .accessibilityHidden(true)
                Text("内置画风（\(store.builtInPresets.count) 套）")
                    .font(LibraryAppearance.sectionTitleFont)
                    .accessibilityAddTraits(.isHeader)
            }

            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(store.builtInPresets) { preset in
                    builtInPresetCard(preset)
                }
            }
        }
    }

    private func builtInPresetCard(_ preset: StoryImageStylePreset) -> some View {
        let isSelected = preset.id == activeStyleID
        let swatch = StoryImageStyleVisualMeta.swatch(for: preset, fallbackAccent: appearance.accent)

        return Button {
            selectPreset(preset)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [swatch.startColor, swatch.endColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: swatch.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .accessibilityHidden(true)
                    }
                    .frame(width: 24, height: 24)

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(appearance.accent)
                            .accessibilityHidden(true)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSelected ? appearance.accent : appearance.foreground)
                        .lineLimit(1)
                    Text(preset.subtitle)
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(
                isSelected ? appearance.accentSoft : appearance.surface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? appearance.accent : appearance.edge.opacity(0.75),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("story.imageStyle.preset.\(preset.id)")
    }

    private var customPresetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(appearance.sealAccent)
                    .frame(width: 3, height: 14)
                    .accessibilityHidden(true)
                Text("自定义画风")
                    .font(LibraryAppearance.sectionTitleFont)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button {
                    StoryHaptics.selection()
                    editorTarget = .create
                } label: {
                    Label("新建画风", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.imageStyle.addCustom")
            }

            if store.customPresets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("尚未创建自定义画风")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text("可以保存自己常用的英文或中文画风提示词（如特定画师风格、光影胶片感、国漫线条等），在故事内随时一键切换。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.7), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(store.customPresets) { preset in
                        customPresetRow(preset)
                    }
                }
            }
        }
    }

    private func customPresetRow(_ preset: StoryImageStylePreset) -> some View {
        let isSelected = preset.id == activeStyleID
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    selectPreset(preset)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(preset.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isSelected ? appearance.accent : appearance.foreground)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(appearance.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        if !preset.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(preset.subtitle)
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .lineLimit(2)
                        }
                        Text(preset.promptTokens)
                            .font(.caption2.monospaced())
                            .foregroundStyle(appearance.secondary.opacity(0.88))
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    Button {
                        StoryHaptics.selection()
                        editorTarget = .edit(preset)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 30, height: 30)
                            .background(appearance.subtleSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑画风 \(preset.name)")

                    Button {
                        StoryHaptics.selection()
                        pendingDeletePreset = preset
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .frame(width: 30, height: 30)
                            .background(appearance.sealSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除画风 \(preset.name)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? appearance.accentSoft : appearance.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected ? appearance.accent : appearance.edge.opacity(0.75),
                    lineWidth: isSelected ? 1.2 : 0.75
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.imageStyle.custom.\(preset.id)")
    }

    private func selectPreset(_ preset: StoryImageStylePreset) {
        StoryHaptics.selection()
        switch mode {
        case .globalDefault:
            store.select(id: preset.id)
        case .localOverride(_, let onPick):
            localSelectedID = preset.id
            onPick(preset)
        }
    }
}

// MARK: - Custom Style Editor Sheet

@MainActor
private struct StoryImageStyleEditorSheet: View {
    let appearance: LibraryAppearance
    let existingPreset: StoryImageStylePreset?
    let onSave: (StoryImageStylePreset, Bool) -> Void

    @State private var nameText: String
    @State private var subtitleText: String
    @State private var promptTokensText: String
    @State private var setAsDefault: Bool
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable {
        case name, subtitle, tokens
    }

    init(
        appearance: LibraryAppearance,
        existingPreset: StoryImageStylePreset?,
        onSave: @escaping (StoryImageStylePreset, Bool) -> Void
    ) {
        self.appearance = appearance
        self.existingPreset = existingPreset
        self.onSave = onSave
        _nameText = State(initialValue: existingPreset?.name ?? "")
        _subtitleText = State(initialValue: existingPreset?.subtitle ?? "")
        _promptTokensText = State(initialValue: existingPreset?.promptTokens ?? "")
        _setAsDefault = State(initialValue: existingPreset == nil)
    }

    private var trimmedName: String {
        nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedSubtitle: String {
        subtitleText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedTokens: String {
        promptTokensText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !trimmedTokens.isEmpty
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var previewComposedPrompt: String {
        let draft = StoryImageStylePreset(
            id: existingPreset?.id ?? "preview",
            name: trimmedName,
            subtitle: trimmedSubtitle,
            promptTokens: trimmedTokens,
            isBuiltIn: false
        )
        return StoryImageStylePreset.composePrompt(base: "雨夜孤灯下的青石长巷", style: draft)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        fieldBlock(
                            title: "画风名称",
                            hint: "简短易辨认的名称，例如「日系水粉」「电影胶片」"
                        ) {
                            TextField("", text: $nameText)
                                .focused($focusedField, equals: .name)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .subtitle }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay { fieldBorder(isHighlighted: focusedField == .name) }
                                .accessibilityIdentifier("story.imageStyle.editor.name")
                        }

                        fieldBlock(
                            title: "风格简介（可选）",
                            hint: "一句话说明色彩、笔触或氛围特点"
                        ) {
                            TextField("", text: $subtitleText)
                                .focused($focusedField, equals: .subtitle)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .tokens }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay { fieldBorder(isHighlighted: focusedField == .subtitle) }
                                .accessibilityIdentifier("story.imageStyle.editor.subtitle")
                        }

                        fieldBlock(
                            title: "画风提示词（Prompt Tokens）",
                            hint: "生图时会自动拼接到场景提示词之前，支持英文或中文关键词"
                        ) {
                            TextField("", text: $promptTokensText, axis: .vertical)
                                .font(.caption.monospaced())
                                .lineLimit(3...7)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .focused($focusedField, equals: .tokens)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay { fieldBorder(isHighlighted: focusedField == .tokens) }
                                .accessibilityIdentifier("story.imageStyle.editor.tokens")
                        }

                        Toggle(isOn: $setAsDefault) {
                            Text("保存后设为默认生图画风")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                        }
                        .tint(appearance.accent)
                    }
                    .padding(16)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("拼接效果预览")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                        Text(previewComposedPrompt)
                            .font(.caption2.monospaced())
                            .foregroundStyle(appearance.foreground.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button {
                        saveAndDismiss()
                    } label: {
                        Text(existingPreset == nil ? "保存自定义画风" : "更新画风预设")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: primaryButtonForeground,
                        surface: appearance.accent,
                        cornerRadius: 14
                    ))
                    .disabled(!canSave)
                    .accessibilityIdentifier("story.imageStyle.editor.save")
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle(existingPreset == nil ? "新建自定义画风" : "编辑画风")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { focusedField = nil }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
            }
        }
        .accessibilityIdentifier("story.imageStyle.editor.sheet")
    }

    private func fieldBlock<Content: View>(
        title: String,
        hint: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            content()
            Text(hint)
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fieldBorder(isHighlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(
                isHighlighted ? appearance.accent.opacity(0.75) : appearance.edge.opacity(0.82),
                lineWidth: isHighlighted ? 1.0 : 0.8
            )
            .allowsHitTesting(false)
    }

    private func saveAndDismiss() {
        guard canSave else { return }
        let preset = StoryImageStylePreset(
            id: existingPreset?.id ?? "custom-\(UUID().uuidString.lowercased())",
            name: trimmedName,
            subtitle: trimmedSubtitle,
            promptTokens: trimmedTokens,
            isBuiltIn: false
        )
        StoryHaptics.success()
        onSave(preset, setAsDefault)
        dismiss()
    }
}
