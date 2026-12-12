import ReaderDomain
import SwiftUI

@MainActor
struct StoryChatDependencySection: View {
    let preview: StoryChatDependencyPreview
    let selection: StoryChatDependencyPreview.Selection

    var body: some View {
        Section {
            LabeledContent("讲者位置", value: "已绑 \(selection.bound) · 未绑 \(selection.unbound)")
            Text(headerDescription).font(.footnote).foregroundStyle(.secondary)
            LabeledContent("已选卡内置世界书", value: "\(selection.included) / \(selection.embedded) 份带入")
            if selection.included > 0 {
                Text("共 \(selection.entries) 条，原卡启用 \(selection.enabledEntries) 条。是否触发取决于本局设置和上下文。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if preview.declaredWorldBookLabels > 0 {
                let found = selection.labelsInSelectedSources
                let uncertain = preview.declaredWorldBookLabels - found
                Text("世界书字段含 \(preview.declaredWorldBookLabels) 个不同的文本标识。待带入条目中有 \(found) 个同名来源，另外 \(uncertain) 个未匹配。名称相同不能证明版本一致。")
                    .font(.footnote)
            }
            LabeledContent("选中卡片的扩展", value: "正则 \(selection.regexRules) · 助手脚本 \(selection.helpers)")
            Text("卡内助手脚本默认未授权。聊天中的插件、独立世界书和预设不会自动安装或绑定。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("迁移前核对 · 本次会带入什么")
        } footer: {
            Text("未绑定仅指本次未选。未匹配的名称也可能来自其他来源或已改名，本页不检查全局资源。")
        }
        .accessibilityIdentifier("story.chat.dependencies.selection")

        Section {
            if preview.traces.isEmpty {
                Text("未发现可识别的依赖字段。仅凭聊天文件无法判断原环境用了哪些卡片、世界书和插件。")
            }
            ForEach(preview.traces) { trace in
                VStack(alignment: .leading, spacing: 4) {
                    Text(kindName(trace.kind)).font(.subheadline.bold())
                    Text(locations(trace)).font(.caption).foregroundStyle(.secondary)
                    Text("非空字段 \(trace.populated) · 空值或格式未识别 \(trace.emptyOrUnclear)")
                        .font(.footnote)
                }
            }
            LabeledContent("可带入的聊天变量", value: "\(preview.variableCount) 项")
            if preview.unclassified > 0 {
                Text("\(preview.unclassified) 处其他元数据无法分类，可能含普通设置或扩展信息。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("聊天文件里的线索")
        } footer: {
            Text("按解析后的元数据字段计数，不能据此确认必需项、安装状态或脚本兼容性。未显示原始键值或消息正文。不会访问附件地址、下载资源或发送请求。")
        }
        .accessibilityIdentifier("story.chat.dependencies.traces")
    }

    private var headerDescription: String {
        let header: String
        if !preview.headerPresent { header = "没有文件头" }
        else if preview.hasHeaderName { header = "文件头含角色名" }
        else { header = "文件头未指定有效角色名" }
        return "\(header)。角色消息中有 \(preview.namedSpeakerCount) 个不同署名。署名不能验证原卡。"
    }

    private func locations(_ trace: StoryChatDependencyPreview.Trace) -> String {
        let labels: [String] = StoryChatDependencyPreview.Location.allCases.compactMap { location in
            guard trace.locations.contains(location) else { return nil }
            switch location {
            case .header: return "文件头"
            case .metadata: return "聊天元数据"
            case .message: return "消息字段"
            case .candidate: return "候选元数据"
            }
        }
        return labels.joined(separator: "、")
    }

    private func kindName(_ kind: StoryChatDependencyPreview.Kind) -> String {
        switch kind {
        case .card: "角色卡或人物标识"
        case .avatar: "头像引用"
        case .worldBook: "世界书"
        case .preset: "预设"
        case .helper: "助手或脚本"
        case .regex: "正则"
        case .quickReply: "快捷回复"
        case .plugin: "插件或扩展容器"
        case .media: "媒体或附件"
        }
    }
}
