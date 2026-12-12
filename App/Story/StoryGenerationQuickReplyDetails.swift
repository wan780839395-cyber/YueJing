import ReaderDomain
import SwiftUI

struct StoryGenerationQuickReplyDetails: View {
    let effects: [StoryGenerationQuickReply]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("本轮快捷回复", systemImage: "text.bubble").font(.subheadline.bold())
            Text("发送将采用以下提议，回复成功后才保存变量。后续脚本或回复仍可更新同一变量。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(effects) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.event + " · " + item.title).font(.footnote.bold())
                    if let reason = item.skipped {
                        Text("本轮跳过 · " + reason).foregroundStyle(.secondary)
                    } else {
                        if let text = item.plan.draft {
                            Text("拟用输入").font(.caption)
                            Text(text)
                            Text("涉及输入改写时，此次预览不提前发送给远端检索和独立骰子模型。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !item.plan.alerts.isEmpty { Text(item.plan.alerts.joined(separator: "\n")) }
                        fields(item.plan.updates, title: "本局变量")
                        fields(item.plan.globals, title: "全局变量 · 会影响其他对话")
                        if let calls = item.plan.calls, !calls.isEmpty {
                            Text("调用 " + calls.map { $0.set.isEmpty ? $0.label : $0.set + "." + $0.label }.joined(separator: " → "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private func fields(_ values: [String: String], title: String) -> some View {
        if !values.isEmpty {
            Text(title).font(.caption.weight(.medium))
            ForEach(values.keys.sorted(), id: \.self) { key in
                Text(key + " → " + (values[key] ?? "")).font(.footnote.monospaced())
            }
        }
    }
}
