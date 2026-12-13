import ReaderDomain
import SwiftUI

enum LibraryShelfFormatFilter: String, CaseIterable, Sendable {
    case all, epub, txt

    var title: String {
        switch self {
        case .all: "全部"
        case .epub: "EPUB"
        case .txt: "TXT"
        }
    }
}

@MainActor
struct LibraryHeaderView: View {
    let bookCount: Int
    let appearance: LibraryAppearance
    var txtCount: Int = 0
    var epubCount: Int = 0
    var selectedFilter: LibraryShelfFormatFilter = .all
    var onSelectFilter: ((LibraryShelfFormatFilter) -> Void)? = nil
    var canImport: Bool = false
    var onImport: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Namespace private var filterNamespace

    private var showsInteractiveFilter: Bool {
        onSelectFilter != nil && (selectedFilter != .all || (txtCount > 0 && epubCount > 0))
    }

    var body: some View {
        let largeText = dynamicType.isAccessibilitySize
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                if !largeText {
                    YueJingBrandMark(tint: appearance.accent, sealTint: appearance.sealAccent, size: 43, animated: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("书架")
                        .font(.system(.title, design: .serif).weight(.bold))
                        .foregroundStyle(appearance.foreground)
                        .accessibilityAddTraits(.isHeader)
                    if !largeText { shelfSummary }
                }
                Spacer(minLength: 0)
                if let onImport {
                    Button(action: onImport) {
                        Group {
                            if largeText { Text("导入") }
                            else { Label("导入", systemImage: "plus") }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(minWidth: 44, minHeight: LibraryAppearance.minimumControlHeight)
                        .fixedSize(horizontal: true, vertical: true)
                    }
                    .buttonStyle(AppControlButtonStyle(foreground: appearance.page, surface: appearance.accent))
                    .accessibilityLabel("导入书籍")
                    .disabled(!canImport)
                    .accessibilityHint("支持导入 TXT 与本地非 DRM 可重排 EPUB")
                }
            }

            // Keep the count out of the narrow gap between the emblem and import action.
            if largeText { shelfSummary }

            if showsInteractiveFilter {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(.all, count: bookCount)
                        filterChip(.epub, count: epubCount)
                        filterChip(.txt, count: txtCount)
                    }
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var shelfSummary: some View {
        Text(subtitle)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(appearance.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var subtitle: String {
        if bookCount == 0 { return "阅境 · 浑仪书阁" }
        if showsInteractiveFilter { return "阅境 · \(bookCount) 册藏书" }
        return "\(epubCount > 0 ? "EPUB" : "TXT") · \(bookCount) 册藏书"
    }

    private func filterChip(_ filter: LibraryShelfFormatFilter, count: Int) -> some View {
        let selected = selectedFilter == filter
        return Button {
            guard !selected else { return }
            StoryHaptics.selection()
            onSelectFilter?(filter)
        } label: {
            HStack(spacing: 5) {
                Text(filter.title)
                    .font(.caption.weight(selected ? .semibold : .medium))
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        selected ? appearance.accent.opacity(0.16) : appearance.subtleSurface.opacity(0.8),
                        in: Capsule()
                    )
            }
            .foregroundStyle(selected ? appearance.accent : appearance.secondary)
            .padding(.leading, 12)
            .padding(.trailing, 9)
            .frame(minWidth: 44, minHeight: 36)
            .background {
                if selected {
                    if reduceMotion {
                        Capsule().fill(appearance.accentSoft)
                    } else {
                        Capsule().fill(appearance.accentSoft)
                            .matchedGeometryEffect(id: "shelf.filter.pill", in: filterNamespace)
                    }
                } else {
                    Capsule().fill(appearance.surface.opacity(0.85))
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected ? appearance.accent.opacity(0.50) : appearance.edge.opacity(0.75),
                        lineWidth: selected ? 1.0 : 0.65
                    )
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(YuePressStyle())
        .accessibilityLabel("筛选\(filter.title)，共 \(count) 册")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("library.shelf.filter.\(filter.rawValue)")
    }


}
