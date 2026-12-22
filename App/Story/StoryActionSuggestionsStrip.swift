import Foundation
import ReaderDomain
import SwiftUI

/// Compact editorial end-of-act action suggestion list shown directly below
/// the latest settled narration (or opening when no turns exist).
/// Tapping an item only populates or explicitly appends to the shared editable draft;
/// it never auto-prepares, auto-sends, auto-confirms, or silently overwrites an existing draft.
@MainActor
struct StoryActionSuggestionsStrip: View {
    let actLabel: String
    let choices: [String]
    var tips: String? = nil
    let currentDraft: String
    let blockedChoice: String?
    let isDisabled: Bool
    let style: StoryResolvedStyle
    let reduceMotion: Bool
    let onSelectChoice: (String) -> Void
    let onAppendBlockedChoice: (String) -> Void
    let onDismissBlockedChoice: () -> Void

    private var trimmedDraft: String {
        currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasExistingDraft: Bool {
        !trimmedDraft.isEmpty
    }

    var body: some View {
        let rowRadius = max(10, style.cardCornerRadius - 4)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Text(actLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("story.suggestions.section")
                Spacer(minLength: 6)
                Text("点选填入草稿，可继续编辑")
                    .font(.caption2)
                    .foregroundStyle(style.secondary)
            }

            if let trimmedTips = tips?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedTips.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb.min")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.sealAccent)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(trimmedTips)
                        .font(.caption)
                        .lineSpacing(3.5)
                        .foregroundStyle(style.foreground.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.sealSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: max(8, rowRadius - 2), style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: max(8, rowRadius - 2), style: .continuous)
                        .strokeBorder(style.sealAccent.opacity(0.32), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.suggestions.tips")
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                    let isCurrentDraft = StoryDraftChoiceEdit.decide(draft: currentDraft, choice: choice) == .focus
                    let isBlockedTarget = blockedChoice == choice

                    Button {
                        onSelectChoice(choice)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isCurrentDraft ? style.primaryButtonForeground : style.accent)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(
                                    isCurrentDraft ? style.accent : style.accentSoft,
                                    in: Circle()
                                )
                                .padding(.top, 2)
                                .accessibilityHidden(true)

                            Text(choice)
                                .font(.subheadline)
                                .lineSpacing(4)
                                .foregroundStyle(style.foreground.opacity(0.94))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)

                            Image(systemName: isCurrentDraft ? "checkmark.circle.fill" : "pencil.line")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(isCurrentDraft ? style.accent : style.secondary.opacity(0.75))
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
                        .background(
                            (isCurrentDraft ? style.accentSoft.opacity(0.78) : style.surface.opacity(0.9)),
                            in: RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
                                .strokeBorder(
                                    isBlockedTarget
                                        ? style.sealAccent.opacity(0.65)
                                        : (isCurrentDraft ? style.accent.opacity(0.55) : style.edge.opacity(0.75)),
                                    lineWidth: (isCurrentDraft || isBlockedTarget) ? 1.0 : 0.7
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .opacity(isDisabled ? 0.55 : 1)
                    .accessibilityLabel("行动建议 \(index + 1)：\(choice)")
                    .accessibilityValue(isCurrentDraft ? "已加入行动草稿" : "")
                    .accessibilityHint(
                        isCurrentDraft
                            ? "当前草稿已包含此建议，点按聚焦编辑"
                            : (hasExistingDraft ? "当前草稿已有内容，点按不会覆盖" : "点按填入底部行动草稿，不会自动发送")
                    )
                    .accessibilityIdentifier("story.suggestions.choice.\(index)")
                }
            }

            if let blockedChoice, hasExistingDraft {
                draftConflictBanner(choice: blockedChoice)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 2)
    }

    private func draftConflictBanner(choice: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(style.sealAccent)
                    .accessibilityHidden(true)
                Text("当前行动草稿已有内容，未自动覆盖。可先清空后再选，或追加到草稿末尾。")
                    .font(.caption)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    appendChoiceButton(choice: choice)
                    dismissConflictButton
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    appendChoiceButton(choice: choice)
                    dismissConflictButton
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(style.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style.sealAccent.opacity(0.38), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.suggestions.conflictBanner")
    }

    private func appendChoiceButton(choice: String) -> some View {
        Button {
            onAppendBlockedChoice(choice)
        } label: {
            Label("追加到草稿末尾", systemImage: "plus.circle")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .frame(minHeight: 34)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: style.accent,
            surface: style.surface,
            border: style.accent.opacity(0.35),
            cornerRadius: 10
        ))
        .disabled(isDisabled)
        .accessibilityIdentifier("story.suggestions.append")
    }

    private var dismissConflictButton: some View {
        Button {
            onDismissBlockedChoice()
        } label: {
            Text("保持原草稿")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .frame(minHeight: 34)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: style.secondary,
            surface: style.surface.opacity(0.8),
            border: style.edge.opacity(0.75),
            cornerRadius: 10
        ))
        .accessibilityIdentifier("story.suggestions.dismissConflict")
    }
}
