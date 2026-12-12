import ReaderDomain
import SwiftUI

struct StoryQuickOffer {
    let actionID: UUID
    let event: StoryQuickReplyEvent
    let lastTurn: StoryTurn?
    let perspective: StorySession
}

struct StoryQuickReplyDecision {
    let review: StoryQuickReplyReview
    let text: String
    let applyChanges: Bool
    let previewModel: Bool
}

struct StoryQuickReplyReviewView: View {
    let review: StoryQuickReplyReview
    let choose: (StoryQuickReplyDecision) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(review: StoryQuickReplyReview, choose: @escaping (StoryQuickReplyDecision) -> Void) {
        self.review = review
        self.choose = choose
        _text = State(initialValue: review.plan.draft ?? review.baseDraft)
    }

    var body: some View {
        let plan = review.plan
        NavigationStack {
            Form {
                if let event = review.event { Text("由「\(event.title)」触发").foregroundStyle(.secondary) }
                if let unsupported = plan.unsupported {
                    Section {
                        Label("这条动作包含暂不支持的命令或格式「\(unsupported)」。已保留整个原文，所有步骤都没有执行。", systemImage: "text.badge.xmark")
                    }
                }
                if let calls = plan.calls, !calls.isEmpty {
                    Section("依次调用的快捷回复") {
                        ForEach(Array(calls.enumerated()), id: \.offset) { index, call in
                            let action = review.library.first { $0.id == call.id }
                            let name = call.set.isEmpty ? call.label : call.set + "." + call.label
                            DisclosureGroup("\(index + 1) · \(name)") {
                                Text(action?.quickReply?.message ?? "")
                                    .font(.footnote.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                }
                if !plan.alerts.isEmpty { Section("脚本提示") { Text(plan.alerts.joined(separator: "\n")) } }
                if plan.draft != nil {
                    Section("执行后的输入框") {
                        TextEditor(text: $text).frame(minHeight: 100)
                    }
                    if !review.baseDraft.isEmpty {
                        Section("原草稿") {
                            Text(review.baseDraft).foregroundStyle(.secondary)
                            Button("把原草稿放在前面") { text = review.baseDraft + "\n" + text }
                        }
                    }
                }
                if !plan.messages.isEmpty {
                    Section("将写入本局的消息") {
                        ForEach(Array(plan.messages.enumerated()), id: \.offset) { _, message in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(author(message)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Text(message.text).textSelection(.enabled)
                            }
                        }
                    }
                }
                if !plan.updates.isEmpty { changes("本局变量", before: review.local, after: plan.updates) }
                if !plan.globals.isEmpty { changes("全局变量 · 会影响其他对话", before: review.global, after: plan.globals) }
                if let definition = review.action.quickReply {
                    DisclosureGroup("查看原始动作") {
                        Text(definition.message).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                actions
            }
            .navigationTitle(review.action.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func author(_ message: StoryQuickReplyPlan.Message) -> String {
        switch message.kind {
        case .user, .ooc: return review.session.playerName
        case .assistant, .pair: return message.name ?? review.session.characterName
        case .system: return "本地注释"
        case .narrator: return "旁白"
        }
    }

    private func changes(_ title: String, before: [String: String], after: [String: String]) -> some View {
        Section {
            ForEach(after.keys.sorted(), id: \.self) { key in
                VStack(alignment: .leading, spacing: 3) {
                    Text(key).font(.caption.monospaced())
                    Text("\(before[key] ?? "未设置") → \(after[key] ?? "")").textSelection(.enabled)
                }
            }
        } header: { Text(title) }
    }

    private var actions: some View {
        let plan = review.plan
        let edits = !plan.updates.isEmpty || !plan.globals.isEmpty || !plan.messages.isEmpty
        return Section {
            if plan.draft != nil {
                Button("只更新输入框") { finish(apply: false, preview: false) }
            }
            if plan.unsupported == nil {
                if edits {
                    Button("应用以上本地改动") { finish(apply: true, preview: false) }
                }
                if plan.requestReply {
                    Button(edits ? "应用改动并预览模型请求" : "预览模型请求") { finish(apply: true, preview: true) }
                }
                if !edits && plan.draft == nil && !plan.requestReply {
                    Button("知道了") { dismiss() }
                }
            }
        } footer: {
            Text("模型请求另行确认。已经应用的本地改动会留在当前存档。")
        }
    }

    private func finish(apply: Bool, preview: Bool) {
        choose(.init(review: review, text: text, applyChanges: apply, previewModel: preview))
        dismiss()
    }
}

@MainActor
final class StoryQuickReplyLaunch {
    static let shared = StoryQuickReplyLaunch()
    private var entered = false
    private var lastChat: UUID?

    func events(for id: UUID, empty: Bool, defaults: UserDefaults = .standard) -> Set<StoryQuickReplyEvent> {
        var events: Set<StoryQuickReplyEvent> = []
        if !entered { events.insert(.startup); entered = true }
        if lastChat != id { events.insert(.changed); lastChat = id }
        let key = "story.quickreply.entered." + id.uuidString
        if empty && !defaults.bool(forKey: key) { events.insert(.newChat) }
        defaults.set(true, forKey: key)
        return events
    }
}
