import Foundation
import ReaderDomain
import SwiftUI

/// Only presentation data belongs here. Consent and runtime state are never restored.
struct StoryPluginDisplayBackup: Codable, Sendable {
    let metadata: StoryDeclarativePluginSettings.PluginImportMetadata?
    let suite: String?
}

@MainActor
struct StoryPluginRollbackReview: View {
    let current: StoryDeclarativePluginSpec
    let restore: (StoryDeclarativePluginStorage.Rollback) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var old: StoryDeclarativePluginStorage.Rollback?
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            StoryWorkshopReviewList { appearance in
                Section("当前版本") {
                    HStack(spacing: 12) {
                        YueSeal(systemImage: "clock.arrow.circlepath", appearance: appearance, selected: old != nil)
                        Text(verbatim: current.name).font(.headline)
                    }
                    LabeledContent("状态", value: current.enabled ? "已启用" : "已停用")
                }
                if let old {
                    Section("保存在本机的上一版") {
                        LabeledContent("名称", value: old.spec.name)
                        LabeledContent("版本号", value: old.version ?? "未记录")
                        LabeledContent("规则与工具", value: "\(old.spec.rules.count) 条规则 · \(old.spec.tools.count) 个工具")
                        if let bundle = old.bundle {
                            LabeledContent("入口", value: bundle.entryPath)
                            if !bundle.files.isEmpty {
                                DisclosureGroup("查看资源清单") {
                                    ForEach(bundle.files.keys.sorted(), id: \.self) { name in Text(name).font(.caption) }
                                }
                            }
                        }
                        if let script = old.spec.scriptSource {
                            NavigationLink("查看原脚本") {
                                StoryWorkshopSourceText(title: "上一版入口", source: .text(script))
                            }
                        }
                    }
                    Section {
                        Button("恢复上一版并暂时停用") {
                            do { try restore(old); dismiss() }
                            catch { issue = "版本已变化或存储失败，请返回扩展列表重新核对。" }
                        }
                        .buttonStyle(.bordered)
                        .tint(appearance.sealAccent)
                        .disabled(issue != nil)
                    } footer: {
                        Text("恢复后，刚才的版本会成为新的上一版。聊天、脚本运行时写下的数据和外部服务不随版本回退。")
                    }
                } else if issue == nil {
                    ProgressView("正在核对本机副本…")
                }
                if let issue { Text(issue).foregroundStyle(.secondary) }
            }
            .navigationTitle("恢复插件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .task {
                guard old == nil else { return }
                let id = current.id
                let previous = await Task.detached(priority: .userInitiated) {
                    try? StoryDeclarativePluginStorage.pendingRollback(forPluginID: id)
                }.value
                guard !Task.isCancelled else { return }
                if let previous { old = previous }
                else { issue = "未找到可用的上一版副本。" }
            }
        }
    }
}
