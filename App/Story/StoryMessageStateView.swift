import ReaderDomain
import SwiftUI

@MainActor
struct StoryMessageStateView: View {
    let session: StorySession
    let turn: StoryTurn
    let service: LibraryService
    let appearance: LibraryAppearance
    let canChoose: Bool
    let onChoice: (String) -> Void
    let onSave: (StoryTurn) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var review: StoryMessageState?
    @State private var errorText: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            List {
                if let review {
                    if !review.choices.isEmpty {
                        Section {
                            ForEach(Array(review.choices.enumerated()), id: \.offset) { _, option in
                                Button {
                                    onChoice(option)
                                    dismiss()
                                } label: {
                                    Text(verbatim: option).multilineTextAlignment(.leading)
                                }
                                .disabled(!canChoose || saving)
                            }
                        } header: {
                            Text("行动选项")
                        } footer: {
                            Text(canChoose ? "选中后先放入草稿，可以改写或取消。" : "这里保留当时的选项。要改变这一幕，请先从这里分支。")
                        }
                    }
                    if !review.changes.isEmpty || review.warning != nil {
                        Section {
                            ForEach(review.changes) { change in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: change.path.isEmpty ? "整份状态" : change.path)
                                        .font(.subheadline.weight(.medium)).textSelection(.enabled)
                                    if let before = change.before {
                                        Text(verbatim: "原值  " + before).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(verbatim: change.after.map { "新值  " + $0 } ?? "删除")
                                        .font(.callout).textSelection(.enabled)
                                }
                            }
                            if let warning = review.warning { Text(warning).font(.callout) }
                            if review.canSave {
                                Button("将还原的状态保存到这条回复") { save(review) }
                                    .disabled(saving)
                                    .accessibilityIdentifier("story.turn.state.save")
                            }
                        } header: {
                            Text("回复提出的变化")
                        } footer: {
                            VStack(alignment: .leading, spacing: 4) {
                                if let sequence = review.baseSequence {
                                    Text(sequence == turn.sequence ? "从本幕玩家发言中的状态开始试算。" : "从第 \(sequence) 幕的状态开始试算。")
                                } else {
                                    Text("未找到更早的状态，试算从空对象开始。")
                                }
                                if review.hasCurrentState {
                                    Text("本条已有 stat_data。以下方保存的记录为准，预览不会重复应用变更。")
                                } else if review.canSave {
                                    Text("仅写入本条消息的 stat_data，保留其他变量。后续回复不会重算，插件自定义校验仍需由原插件完成。")
                                }
                            }
                        }
                    }
                    if turn.assistantText != nil { variables("角色与旁白", review.data) }
                    if turn.userText != nil { variables("玩家", review.userData) }
                } else if errorText == nil {
                    ProgressView("读取本条消息…")
                }
                if let errorText { Text(errorText).font(.callout).foregroundStyle(.secondary) }
            }
            .storyToolSurface(appearance)
            .navigationTitle("第 \(turn.sequence) 幕 · 行动与状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(saving) }
            }
        }
        .tint(appearance.accent)
        .preferredColorScheme(appearance.controlColorScheme)
        .interactiveDismissDisabled(saving)
        .task(id: turn.id) {
            do {
                let snapshot = try await service.reviewStoryMessageState(session: session, expected: turn)
                guard !Task.isCancelled else { return }
                review = snapshot
            } catch {
                if !Task.isCancelled { errorText = "这条消息已变化或暂时无法读取，请返回剧场重开。" }
            }
        }
    }

    private func variables(_ title: String, _ data: String) -> some View {
        Section(title + " · 已保存的楼层变量") {
            if data == "{}" {
                Text("本条还没有楼层变量").foregroundStyle(.secondary)
            } else {
                Text(verbatim: data).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
        }
    }

    private func save(_ review: StoryMessageState) {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let updated = try await service.applyStoryMessageState(review)
                onSave(updated)
                dismiss()
            } catch {
                errorText = "状态未保存。请在当前生成结束后重新打开，核对是否有新回复或插件写入。"
            }
        }
    }
}
