import SwiftUI

/// A presentation-only overlay above the NavigationStack, not inside its content area.
/// The parent retains section, route, import and reader ownership and guards.
@MainActor
struct LibrarySidebarView: View {
    let section: LibrarySection
    @Binding var presented: Bool
    let canNavigate: Bool
    let appearance: LibraryAppearance
    let onSection: (LibrarySection) -> Void
    @AccessibilityFocusState.Binding var focusedControl: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = min(316, max(0, proxy.size.width - 56))
            ZStack(alignment: .leading) {
                if presented {
                    Button { presented = false } label: {
                        Color.black.opacity(appearance.isDarkSurface ? 0.58 : 0.32).ignoresSafeArea()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭侧栏")
                    .transition(.opacity)

                    ZStack(alignment: .topLeading) {
                        appearance.surface.ignoresSafeArea(.container, edges: .vertical)

                        YueJingCelestialBackdrop(
                            appearance: appearance,
                            intensity: 0.85,
                            activeSectionIndex: 0
                        )
                        .ignoresSafeArea(.container, edges: .vertical)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                header.padding(.bottom, 10)

                                sectionCaption("浑仪书阁 · 导航")
                                VStack(spacing: 6) {
                                    ForEach(LibrarySection.allCases, id: \.self) { item in
                                        let selected = item == section
                                        Button {
                                            StoryHaptics.selection()
                                            onSection(item)
                                        } label: {
                                            HStack(spacing: 12) {
                                                ZStack {
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(selected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.65))
                                                    Image(systemName: selected ? item.selectedSymbol : item.symbol)
                                                        .font(.subheadline.weight(selected ? .semibold : .medium))
                                                        .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                                                }
                                                .frame(width: 34, height: 34)
                                                .accessibilityHidden(true)

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.title)
                                                        .font(.body.weight(selected ? .semibold : .medium))
                                                        .foregroundStyle(selected ? appearance.foreground : appearance.secondary)
                                                    Text(sectionSubtitle(for: item))
                                                        .font(.caption2)
                                                        .foregroundStyle(appearance.secondary.opacity(0.85))
                                                        .lineLimit(1)
                                                }

                                                Spacer(minLength: 0)

                                                if selected {
                                                    Circle()
                                                        .fill(appearance.sealAccent)
                                                        .frame(width: 6.5, height: 6.5)
                                                        .shadow(color: appearance.sealAccent.opacity(0.55), radius: 3, x: 0, y: 0)
                                                        .accessibilityHidden(true)
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .background {
                                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                    .fill(selected ? appearance.elevatedSurface.opacity(0.92) : .clear)
                                                    .overlay {
                                                        if selected {
                                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                                .strokeBorder(appearance.accent.opacity(0.32), lineWidth: 0.75)
                                                        }
                                                    }
                                                    .shadow(
                                                        color: selected ? appearance.cardShadow : .clear,
                                                        radius: 8,
                                                        x: 0,
                                                        y: 3
                                                    )
                                                    .allowsHitTesting(false)
                                            }
                                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        }
                                        .buttonStyle(AppControlButtonStyle(foreground: appearance.foreground, cornerRadius: 16))
                                        .disabled(!canNavigate)
                                        .accessibilityValue(selected ? "当前" : "未选中")
                                    }
                                }

                                Spacer(minLength: 24)

                                Rectangle()
                                    .fill(appearance.edge.opacity(0.65))
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 8)
                                    .accessibilityHidden(true)

                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .fill(appearance.accentSoft)
                                            .frame(width: 24, height: 24)
                                        Circle()
                                            .fill(appearance.accent)
                                            .frame(width: 7, height: 7)
                                    }
                                    .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("当前外观 · \(appearance.appAppearance.title)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(appearance.foreground)
                                        Text(appearance.appAppearance.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(appearance.subtleSurface.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.65)
                                        .allowsHitTesting(false)
                                }
                                .padding(.top, 4)
                            }
                            .frame(maxWidth: .infinity, minHeight: max(0, proxy.size.height - 32), alignment: .topLeading)
                            .padding(16)
                        }
                    }
                    .frame(width: width, height: proxy.size.height)
                    .overlay(alignment: .trailing) {
                        LinearGradient(
                            colors: [
                                Color.white.opacity(appearance.isDarkSurface ? 0.14 : 0.65),
                                appearance.edge,
                                appearance.sealAccent.opacity(0.25)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(width: 0.85)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .shadow(color: appearance.shadow, radius: 24, x: 8, y: 0)
                    .accessibilityAction(.escape) { presented = false }
                    .accessibilityIdentifier("library.sidebar")
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: presented)
            .transaction { if reduceMotion { $0.animation = nil } }
        }
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .allowsHitTesting(presented)
    }

    private func sectionSubtitle(for item: LibrarySection) -> String {
        switch item {
        case .shelf: return "离线藏书与原版重排阅读"
        case .explore: return "AI 活页故事剧场与万象"
        case .settings: return "三境外观、离线语音与信息"
        }
    }

    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(appearance.secondary)
            .padding(.horizontal, 8)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            YueJingBrandMark(tint: appearance.accent, sealTint: appearance.sealAccent, size: 38, animated: true)
                .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("阅境")
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text("开卷观星，自有一境")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            }
            Spacer(minLength: 0)
            Button { presented = false } label: {
                Label("关闭菜单", systemImage: "xmark").labelStyle(.iconOnly)
                    .font(AppVisualStyle.actionFont)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.secondary,
                surface: appearance.subtleSurface,
                border: appearance.edge.opacity(0.65),
                cornerRadius: 12
            ))
            .keyboardShortcut(.cancelAction)
            .accessibilityFocused($focusedControl, equals: "library.close")
            .accessibilityIdentifier("library.sidebar.close")
        }
        .padding(.top, 6)
    }
}
