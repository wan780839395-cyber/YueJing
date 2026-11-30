import SwiftUI

/// Presentation only. The parent owns guarded bindings, routes and all business work.
@MainActor
struct LibraryNavigationShell<Shelf: View, Explore: View, Settings: View>: View {
    @Binding var section: LibrarySection
    @Binding var drawerPresented: Bool
    let canNavigate: Bool
    let appearance: LibraryAppearance
    @AccessibilityFocusState.Binding var focusedControl: String?
    let shelf: Shelf
    let explore: Explore
    let settings: Settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Namespace private var dockNamespace

    private var sectionIndex: Int {
        switch section {
        case .shelf: return 0
        case .explore: return 1
        case .settings: return 2
        }
    }

    var body: some View {
        ZStack {
            appearance.page.ignoresSafeArea()

            YueJingCelestialBackdrop(
                appearance: appearance,
                intensity: 1.0,
                activeSectionIndex: sectionIndex
            )
            .ignoresSafeArea()

            rootContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingTabDock
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
                .background {
                    LinearGradient(
                        colors: [
                            appearance.page.opacity(0),
                            appearance.page.opacity(0.82),
                            appearance.page.opacity(0.97)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(.container, edges: .bottom)
                    .allowsHitTesting(false)
                }
                .allowsHitTesting(!drawerPresented && canNavigate)
                .accessibilityHidden(drawerPresented)
        }
        .allowsHitTesting(!drawerPresented)
        .accessibilityHidden(drawerPresented)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    StoryHaptics.selection()
                    drawerPresented = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(appearance.foreground)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.foreground,
                    surface: appearance.surface.opacity(0.75),
                    border: appearance.edge.opacity(0.65),
                    cornerRadius: 14
                ))
                .disabled(!canNavigate || drawerPresented)
                .accessibilityLabel("菜单")
                .accessibilityHidden(drawerPresented)
                .accessibilityFocused($focusedControl, equals: "library.menu")
                .accessibilityIdentifier("library.sidebar.open")
            }
        }
    }

    @ViewBuilder private var rootContent: some View {
        Group {
            switch section {
            case .shelf:
                shelf
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 6)),
                        removal: .opacity
                    ))
            case .explore:
                explore
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 6)),
                        removal: .opacity
                    ))
            case .settings:
                settings
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 6)),
                        removal: .opacity
                    ))
            }
        }
    }

    private var floatingTabDock: some View {
        let topSheen = Color.white.opacity(appearance.isDarkSurface ? 0.18 : 0.85)
        return HStack(spacing: 4) {
            ForEach(LibrarySection.allCases, id: \.self) { item in
                let selected = section == item
                let iconName = selected ? item.selectedSymbol : item.symbol
                Button {
                    guard canNavigate, !drawerPresented else { return }
                    if section != item {
                        StoryHaptics.selection()
                    }
                    if reduceMotion {
                        section = item
                    } else {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                            section = item
                        }
                    }
                } label: {
                    Group {
                        if dynamicType.isAccessibilitySize {
                            VStack(spacing: 2) {
                                Image(systemName: iconName)
                                    .font(.body.weight(selected ? .semibold : .regular))
                                    .accessibilityHidden(true)
                                Text(item.title)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                        } else {
                            HStack(spacing: 6) {
                                Image(systemName: iconName)
                                    .font(.subheadline.weight(selected ? .semibold : .regular))
                                    .scaleEffect(selected && !reduceMotion ? 1.06 : 1.0)
                                    .accessibilityHidden(true)
                                Text(item.title)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                    .padding(.horizontal, dynamicType.isAccessibilitySize ? 8 : 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background {
                        if selected {
                            Group {
                                if reduceMotion {
                                    selectedPillSurface
                                } else {
                                    selectedPillSurface
                                        .matchedGeometryEffect(id: "library.dock.activePill", in: dockNamespace)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canNavigate || drawerPresented)
                .accessibilityLabel(item.title)
                .accessibilityValue(selected ? "当前" : "未选中")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("library.tab.\(item.rawValue)")
            }
        }
        .padding(5)
        .frame(maxWidth: 420)
        .background {
            Capsule()
                .fill(appearance.elevatedSurface.opacity(appearance.isDarkSurface ? 0.94 : 0.96))
                .overlay {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    appearance.accent.opacity(appearance.isDarkSurface ? 0.08 : 0.04),
                                    Color.clear,
                                    appearance.sealAccent.opacity(appearance.isDarkSurface ? 0.06 : 0.03)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
        }
        .overlay {
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [topSheen, appearance.edge.opacity(0.85)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
                .allowsHitTesting(false)
        }
        .shadow(color: appearance.shadow, radius: 18, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.dock")
    }

    private var selectedPillSurface: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [
                        appearance.accentSoft,
                        appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.65 : 0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                appearance.accent.opacity(0.45),
                                appearance.sealAccent.opacity(0.20)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .shadow(color: appearance.accent.opacity(appearance.isDarkSurface ? 0.22 : 0.10), radius: 8, x: 0, y: 2)
    }
}
