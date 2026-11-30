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
    var showsShelfTitle: Bool = true
    var txtCount: Int = 0
    var epubCount: Int = 0
    var selectedFilter: LibraryShelfFormatFilter = .all
    var onSelectFilter: ((LibraryShelfFormatFilter) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var filterNamespace

    private var showsInteractiveFilter: Bool {
        onSelectFilter != nil && (selectedFilter != .all || (txtCount > 0 && epubCount > 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                YueJingBrandMark(
                    tint: appearance.accent,
                    sealTint: appearance.sealAccent,
                    size: 36,
                    animated: true
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("阅境 · 浑仪书阁")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                        Circle()
                            .fill(appearance.sealAccent)
                            .frame(width: 4, height: 4)
                            .accessibilityHidden(true)
                        Text(appearance.appAppearance.title)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    }
                    Text(showsShelfTitle ? "书架" : "开卷观星，自有一境。")
                        .font(showsShelfTitle ? LibraryAppearance.titleFont : .system(.title2, design: .serif).weight(.bold))
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Image(systemName: "books.vertical.fill")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("\(bookCount) 册")
                        .font(.caption.weight(.bold).monospacedDigit())
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(appearance.accentSoft, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(appearance.accent.opacity(0.32), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            if showsShelfTitle {
                Text("开卷观星，自有一境。")
                    .font(.system(.subheadline, design: .serif))
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsInteractiveFilter {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(.all, count: bookCount)
                        filterChip(.epub, count: epubCount)
                        filterChip(.txt, count: txtCount)
                    }
                    .padding(.vertical, 2)
                }
            } else if bookCount > 0 && (txtCount > 0 || epubCount > 0) {
                HStack(spacing: 8) {
                    if epubCount > 0 {
                        statChip("EPUB", count: epubCount, tint: appearance.accent, fill: appearance.accentSoft)
                    }
                    if txtCount > 0 {
                        statChip("TXT", count: txtCount, tint: appearance.secondary, fill: appearance.subtleSurface)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(appearance.foreground)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func filterChip(_ filter: LibraryShelfFormatFilter, count: Int) -> some View {
        let selected = selectedFilter == filter
        return Button {
            if selectedFilter != filter {
                StoryHaptics.selection()
            }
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
        .buttonStyle(.plain)
        .accessibilityLabel("筛选\(filter.title)，共 \(count) 册")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("library.shelf.filter.\(filter.rawValue)")
    }

    private func statChip(_ label: String, count: Int, tint: Color, fill: Color) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.caption2.weight(.semibold))
            Text("\(count)")
                .font(.caption2.monospacedDigit())
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(fill, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
    }
}
