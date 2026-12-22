import ReaderDomain
import SwiftUI

/// An explicit user change to the transcript must not replay a new-chat event.
enum StoryTheaterEntry: Equatable {
    case history
    case created
    case changed(StoryTurnBranchAction, Int)

    var isTimelineChange: Bool {
        if case .changed = self { return true }
        return false
    }

    var receipt: String? {
        guard case .changed(let action, let sequence) = self else { return nil }
        switch action {
        case .deleteOnly: return "已移去第 \(sequence) 幕，后文已重新编号。原线保留在分支图。"
        case .deleteThroughLatest: return "已回到第 \(sequence) 幕之前。原线保留在分支图。"
        case .continueFromHere: return "已保留到第 \(sequence) 幕。下一幕从这里开始，原线保留在分支图。"
        }
    }
}

/// Keep the child off the theater's inline SwiftUI value until the sheet has closed.
final class CompletedTurnReview {
    let child: StorySession
    let action: StoryTurnBranchAction
    let sequence: Int
    let parentID: UUID

    init(child: StorySession, action: StoryTurnBranchAction, review: StoryTurnReview) {
        self.child = child
        self.action = action
        self.sequence = review.target.sequence
        self.parentID = review.session.id
    }
}

/// Snapshot the row and its complete branch at the moment the reader asks.
/// A late edit or a newly arrived answer cannot change what the confirmation means.
final class StoryTurnReview: Identifiable, Sendable {
    enum Intent: Sendable { case remove, resume }

    let id = UUID()
    let session: StorySession
    let target: StoryTurn
    let turns: [StoryTurn]
    let intent: Intent

    init(session: StorySession, target: StoryTurn, turns: [StoryTurn], intent: Intent) {
        self.session = session
        self.target = target
        self.turns = turns
        self.intent = intent
    }

    var actions: [StoryTurnBranchAction] {
        switch intent {
        case .resume: return [.continueFromHere]
        case .remove:
            return target.id == turns.last?.id ? [.deleteThroughLatest] : [.deleteOnly, .deleteThroughLatest]
        }
    }

    var heading: String {
        switch intent {
        case .resume: return "从第 \(target.sequence) 幕继续"
        case .remove: return "删除第 \(target.sequence) 幕"
        }
    }

    func title(_ action: StoryTurnBranchAction) -> String {
        let n = target.sequence
        switch action {
        case .continueFromHere: return "保留到第 \(n) 幕，打开新分支"
        case .deleteOnly: return "只删除第 \(n) 幕"
        case .deleteThroughLatest:
            let last = turns.last?.sequence ?? n
            return n == last ? "删除第 \(n) 幕" : "删除第 \(n) 至 \(last) 幕"
        }
    }

    func explanation(_ action: StoryTurnBranchAction) -> String {
        let n = target.sequence
        let end = n > 1 ? "第 \(n - 1) 幕末" : "故事开场"
        switch action {
        case .continueFromHere:
            return "保留这一幕的行动和回复，从第 \(n + 1) 幕接着写。后面的发展留在原线，等待你输入后才继续。"
        case .deleteOnly:
            return "移去这一整幕的行动与回复，后文保留并重新编号。记忆、人物和变量从\(end)接续，后文可能衔接不上。"
        case .deleteThroughLatest:
            return "移去这一整幕\(turns.last?.id == target.id ? "" : "及后面的所有幕")，回到\(end)。"
        }
    }
}

@MainActor
struct StoryTurnHistoryButtons: View {
    let sequence: Int
    let tint: Color
    let select: (StoryTurnReview.Intent) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { buttons }
            VStack(alignment: .leading, spacing: 0) { buttons }
        }
        .font(.footnote.weight(.medium))
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var buttons: some View {
        Button { select(.resume) } label: {
            Label("回到此幕继续", systemImage: "arrow.triangle.branch")
                .foregroundStyle(tint)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("回到第 \(sequence) 幕继续")
        .accessibilityHint("保留原故事，从此幕开一条新分支")
        .accessibilityIdentifier("story.turn.continueHere.\(sequence)")
        Button { select(.remove) } label: {
            Label("删除此幕", systemImage: "trash")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("删除第 \(sequence) 幕")
        .accessibilityHint("选择要移去的范围，原线仍可找回")
        .accessibilityIdentifier("story.turn.remove.\(sequence)")
    }
}

@MainActor
struct StoryTurnReviewSheet: View {
    let review: StoryTurnReview
    let appearance: LibraryAppearance
    let apply: @MainActor (StoryTurnBranchAction) async throws -> Void
    @State private var submitting: StoryTurnBranchAction?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("原线会保留在分支图里，随时可以回去。", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline)
                        .foregroundStyle(appearance.secondary)
                    ForEach(review.actions, id: \.rawValue) { action in
                        choice(action)
                    }
                    if let problem {
                        Text(problem)
                            .foregroundStyle(appearance.sealAccent)
                            .font(.callout)
                            .accessibilityIdentifier("story.turn.review.problem")
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.vertical, 20)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(review.heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(submitting != nil)
                        .accessibilityIdentifier("story.turn.review.cancel")
                }
            }
        }
        .interactiveDismissDisabled(submitting != nil)
        .task(id: submitting) {
            guard let submitting else { return }
            do {
                try await apply(submitting)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error as? StoryTurnError == .staleCount
                    ? "这段故事刚有变动。请返回确认最新内容，再选择一次。"
                    : "没能打开新分支。原线仍在，请返回查看故事后再试。"
                self.submitting = nil
            }
        }
    }

    private func choice(_ action: StoryTurnBranchAction) -> some View {
        let resume = action == .continueFromHere
        let tint = resume ? appearance.accent : appearance.sealAccent
        return Button {
            guard submitting == nil else { return }
            problem = nil
            submitting = action
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Label(review.title(action), systemImage: resume ? "arrow.triangle.branch" : "trash")
                        .font(.headline)
                        .foregroundStyle(tint)
                    Spacer(minLength: 0)
                    if submitting == action { ProgressView().tint(tint) }
                }
                Text(review.explanation(action))
                    .font(.subheadline)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(tint.opacity(0.26), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(submitting != nil)
        .accessibilityIdentifier("story.turn.review.\(action.rawValue)")
    }
}
