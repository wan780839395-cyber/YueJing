import ReaderDomain
import SwiftUI

extension StorySession {
    @MainActor
    var lobbySubtitle: String {
        let item = self
        guard item.profile?.cast != nil || item.isStandalone else { return "\(StoryLaunchView.roleKindTitle(item.roleKind)) · \(item.roleName)" }
        if let count = item.profile?.cast?.presentMembers.count, count > 1 {
            return "\(item.interactionMode.title) · \(item.playerName) 与 \(count) 位角色"
        }
        return "\(item.interactionMode.title) · \(item.playerName) 与 \(item.characterName)"
    }
}

/// Per-row rendering is independent of the setup wizard and the live theater.
@MainActor
struct StoryHubRow: View {
    let item: StorySession
    let theme: StoryWorldTheme?
    let sequence: Int?
    let appearance: LibraryAppearance
    let isLatest: Bool
    let deletingSessionID: UUID?
    let openSession: (StorySession) -> Void
    let requestDeleteSession: (StorySession) -> Void

    var body: some View {
        let isDeletingThis = deletingSessionID == item.id
        let world = theme ?? StoryWorldTheme.resolve(session: item)
        let style = StoryResolvedStyle.resolve(world: world, base: appearance)
        let subtitle = item.lobbySubtitle
        return ZStack(alignment: .topTrailing) {
            Button {
                openSession(item)
            } label: {
                sessionRowCard(item, subtitle: subtitle, style: style, isLatest: isLatest, isDeleting: isDeletingThis)
            }
            .buttonStyle(StoryShelfPressStyle())
            .disabled(deletingSessionID != nil)
            .accessibilityLabel(
                "继续故事，\(item.bookTitle)，\(subtitle)"
                + (StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence).map { "，\($0)" } ?? "")
            )
            .accessibilityValue(sequence.map { $0 == 0 ? "序幕" : "第 \($0) 幕" } ?? "")
            .accessibilityHint("打开已保存的故事")
            .accessibilityIdentifier("story.session.item.\(item.id.uuidString)")
            .contextMenu {
                Button(role: .destructive) {
                    requestDeleteSession(item)
                } label: {
                    Label("删除此故事", systemImage: "trash")
                }
                .disabled(deletingSessionID != nil)
            }

            Menu {
                Button(role: .destructive) {
                    requestDeleteSession(item)
                } label: {
                    Label("删除此故事", systemImage: "trash")
                }
            } label: {
                Group {
                    if isDeletingThis {
                        ProgressView()
                            .tint(appearance.sealAccent)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(style.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .disabled(deletingSessionID != nil)
            .padding(.top, 10)
            .padding(.trailing, 10)
            .accessibilityLabel("更多操作，\(item.bookTitle)，\(item.roleName)")
            .accessibilityIdentifier("story.session.menu.\(item.id.uuidString)")
        }
    }

    private struct StoryShelfPressStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .offset(y: configuration.isPressed && !reduceMotion ? -2 : 0)
                .opacity(configuration.isPressed ? 0.88 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        }
    }

    private func sessionRowCard(_ item: StorySession, subtitle: String, style: StoryResolvedStyle, isLatest: Bool, isDeleting: Bool) -> some View {
        return HStack(spacing: 16) {
            VStack(spacing: 5) {
                Text(String(item.roleName.prefix(1)))
                    .font(.system(size: 24, weight: .semibold, design: .serif)).lineLimit(1)
                Image(systemName: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(style.accent)
            .frame(width: 48, height: 66)
            .background(style.accent.opacity(style.isDark ? 0.09 : 0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 5).strokeBorder(style.accent.opacity(0.38), lineWidth: 0.5).padding(3)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.bookTitle)
                    .font(.system(isLatest ? .title3 : .headline, design: .serif).weight(.semibold))
                    .foregroundStyle(style.foreground).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(style.secondary)
                HStack(spacing: 8) {
                    let branch = StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence)
                    let act = sequence.map { $0 == 0 ? "序幕" : "第 \($0) 幕" }
                    Text([branch, act].compactMap { $0 }.joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(style.accent)
                if sequence == 0, let text = item.displayOpening ?? (item.opening.isEmpty ? nil : item.opening) {
                    Text(String(text.prefix(80))).font(.footnote).foregroundStyle(style.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 18).padding(.trailing, 42).padding(.vertical, isLatest ? 20 : 14)
        .background(style.surface)
        .overlay(alignment: .leading) { Rectangle().fill(style.accent).frame(width: isLatest ? 5 : 3) }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .opacity(isDeleting ? 0.55 : 1.0)
    }
}
