import Foundation
import ReaderDomain
import SwiftUI

@MainActor
struct StoryTavernJSONReview: View {
    typealias Item = StoryTavernJSONImport.Item
    let file: StoryTavernPackageFile
    @Binding var enableNew: Bool
    let install: ([Item]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Item] = []
    @State private var otherTargets: [String: [String]] = [:]
    @State private var chosen: [String: String] = [:]
    @State private var problem: String?
    @State private var confirmReplacement = false

    private var replacementCount: Int {
        items.filter { file.installed[chosen[$0.id] ?? $0.id] != nil }.count
    }

    var body: some View {
        NavigationStack {
            StoryWorkshopReviewList { appearance in
                Section {
                    HStack(spacing: 12) {
                        YueSeal(systemImage: "curlybraces", appearance: appearance, selected: !items.isEmpty)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: file.url.lastPathComponent)
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("本地插件 · JSON").font(.caption).foregroundStyle(appearance.secondary)
                        }
                    }
                    if !items.isEmpty {
                        let count = replacementCount
                        StoryWorkshopMetrics(appearance: appearance, items: [
                            .init("识别插件", "\(items.count)"),
                            .init("将新增", "\(items.count - count)"),
                            .init("已有版本", "\(count)", attention: count > 0)
                        ])
                        .yueRevealTransition()
                    }
                    Text("原样重导保留本机开关。文件中已关闭的脚本和替换版本要手动启用。")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                if items.isEmpty, problem == nil { ProgressView("正在读取并检查插件…") }
                ForEach(items) { item in
                    Section {
                        details(item)
                        destination(item)
                    } header: {
                        Text(item.mapping.spec.name).textCase(nil)
                    }
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(appearance.sealAccent)
                }
                if !items.isEmpty {
                    Section {
                        if replacementCount < items.count { StoryNewPluginChoice(enableNew: $enableNew) }
                        Button {
                            if replacementCount > 0 { confirmReplacement = true }
                            else { commit() }
                        } label: {
                            Label(enableNew && replacementCount < items.count ? "保存 \(items.count) 项并启用新增插件" : "保存 \(items.count) 个插件",
                                  systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("story.tavern.plugins.json.save")
                        .confirmationDialog("核对已安装的插件", isPresented: $confirmReplacement, titleVisibility: .visible) {
                            Button("确认更新并保存", role: .destructive) { commit() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("有 \(replacementCount) 项指向已安装的插件。内容有变化时会替换当前版本，并将当前版本保留为上一版。更早的备份会被替换。")
                        }
                    }
                }
            }
            .navigationTitle("检查插件 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .task(id: file.id) { await inspect() }
        }
    }

    @ViewBuilder private func details(_ item: Item) -> some View {
        let mapping = item.mapping
        Text(mapping.format.displayTitle).font(.subheadline.weight(.semibold))
        if let script = mapping.spec.scriptSource {
            NavigationLink("核对脚本原文") {
                StoryWorkshopSourceText(title: "插件脚本", source: .text(script))
            }
        }
        if let summary = mapping.helperSummary {
            Text(summary.controlDetails).font(.subheadline)
            Text("脚本正文 \(summary.sourceBytes) 字节。按钮和脚本数据随插件保存，连接凭据等敏感字段会被过滤。")
                .font(.footnote).foregroundStyle(.secondary)
            if !mapping.scriptButtons.isEmpty {
                Text("可见按钮 · \(mapping.scriptButtons.joined(separator: "、"))").font(.footnote)
            } else {
                Text("没有可见的预设按钮。启用后仍可从脚本面板或脚本定义的事件入口检查。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let hints = summary.apiHints {
                Text(hints).font(.footnote)
            }
            if item.tier == .partialWithBrowserNetworkHook {
                Text(item.tier.resolvedDetailNote()).font(.footnote).foregroundStyle(.secondary)
            }
            Text("仅按文本标记判断，注释或示例也可能命中。实际加载、请求变化和存储结果仍需运行后核对。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("\(mapping.spec.tools.count) 个工具 · \(mapping.spec.rules.count) 条规则")
            if mapping.format == .extensionManifest {
                Text("单独的清单不包含外部入口和模块。需要完整资源时，请从本地 ZIP 安装。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func destination(_ item: Item) -> some View {
        let selection = chosen[item.id] ?? item.id
        if item.mapping.helperSummary?.derivedID == true {
            Text("原文件没有标识。按脚本、按钮和数据等生成本地标识，同一份文件重导可识别。修改内容后默认另存。")
                .font(.footnote).foregroundStyle(.secondary)
            if let alternatives = otherTargets[item.id], !alternatives.isEmpty {
                Picker("保存到", selection: Binding(
                    get: { chosen[item.id] ?? item.id },
                    set: { chosen[item.id] = $0; problem = nil }
                )) {
                    Text(file.installed[item.id] == nil ? "新增，保留已有版本" : "使用相同标识的版本").tag(item.id)
                    ForEach(Array(alternatives.enumerated()), id: \.element) { index, key in
                        let state = file.installed[key]?.enabled == true ? "启用" : "停用"
                        let label = key.hasPrefix("tavern:") ? "旧版同名项" : "同名项 \(index + 1)"
                        Text("更新\(label)（\(state)）").tag(key)
                    }
                }
            }
        }
        if let old = file.installed[selection] {
            Label("将核对已安装的「\(old.name)」 · 当前\(old.enabled ? "启用" : "停用")", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .yueRevealTransition()
        }
    }

    private func inspect() async {
        guard items.isEmpty else { return }
        do {
            let result = try await StoryTavernJSONImport.inspect(file.url)
            try Task.checkCancellation()
            let metadata = StoryDeclarativePluginSettings.loadMetadataMap()
            for item in result where item.mapping.helperSummary?.derivedID == true {
                let name = item.mapping.spec.name
                otherTargets[item.id] = file.installed.keys.filter { key in
                    guard key != item.id, file.installed[key]?.name == name else { return false }
                    if key == "tavern:\(name)" {
                        return metadata[key] == nil || metadata[key]?.format == .tavernHelperScript
                    }
                    return key.hasPrefix("tavern-helper:") && metadata[key]?.helperSummary?.derivedID == true
                }.sorted()
            }
            items = result
        } catch {
            guard !Task.isCancelled else { return }
            problem = (error as? StoryTavernJSONImport.Failure)?.errorDescription ?? "未能完成插件检查。"
        }
    }

    private func commit() {
        do {
            var seen = Set<String>()
            let reviewed = try items.map { item in
                let target = chosen[item.id] ?? item.id
                guard seen.insert(target).inserted else { throw StoryTavernJSONImport.Failure.duplicateID }
                try file.checkTarget(target)
                return try item.targeting(target)
            }
            install(reviewed)
            dismiss()
        } catch {
            problem = (error as? StoryTavernJSONImport.Failure)?.errorDescription
                ?? "已安装的版本或启用状态有变化，请取消后重新选择文件。"
        }
    }
}

extension StoryTavernHelperSummary {
    var controlDetails: String {
        let script = enabled.map { $0 ? "启用" : "停用" } ?? "未指定"
        let buttons = buttonEnabled.map { $0 ? "开启" : "关闭" } ?? "未指定"
        return "文件内脚本\(script) · 按钮组\(buttons) · 可见 \(visibleButtonCount)/\(buttonCount)"
    }

    var apiHints: String? {
        var lines: [String] = []
        if assignsFetch { lines.append("发现 fetch 赋值，脚本可能代理请求") }
        let others = networkAPIs.filter { !assignsFetch || $0 != "fetch" }
        if !others.isEmpty { lines.append("网页网络接口 · " + others.joined(separator: "、")) }
        if !storageAPIs.isEmpty { lines.append("浏览器存储 · " + storageAPIs.joined(separator: "、")) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
