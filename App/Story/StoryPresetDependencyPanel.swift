import SwiftUI
import ReaderDomain

/// Reads only switches and the selected snapshot. No session, credentials or browser
/// are opened here. Loaded extensions and successful script execution require separate evidence.
@MainActor
struct StoryPresetDependencyPanel: View {
    private typealias Report = StoryPresetDependencyReport
    private typealias Dependency = StoryPresetScriptScan.Dependency

    let version: StoryPresetVersion
    let service: LibraryService?
    let canEdit: Bool
    let appearance: LibraryAppearance
    let onSaved: (StoryPresetVersion) -> Void
    @AppStorage(StoryCustomScheduledTaskStore.masterEnabledKey) private var master = true
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolMode = false
    @AppStorage(StoryPluginBridgeSettings.virtualFetchBridgeEnabledKey) private var bridge = true
    @AppStorage(StoryPluginBridgeSettings.bypassVirtualBridgeKey) private var bypass = false
    @AppStorage(StoryPluginBridgeSettings.allowExternalNetworkKey) private var external = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var render = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey) private var interactive = true
    @State private var open = false
    @State private var report: Report?
    @State private var inspected: Input?
    @State private var filter: Dependency?
    @State private var event: Report.Trigger?
    @State private var reviewOnly = false
    @State private var selected: ScheduleTarget?
    @State private var failed = false

    private struct Input: Equatable {
        let version: StoryPresetVersion
        let settings: Report.Settings
    }
    private struct ScheduleTarget: Identifiable {
        let id = UUID()
        let version: StoryPresetVersion
        let index: Int
    }
    private var settings: Report.Settings {
        .init(master: master, toolMode: toolMode, virtualBridge: bridge && !bypass, externalNetwork: external,
              renderBlocks: render, interactiveBridge: interactive)
    }

    var body: some View {
        let input = Input(version: version, settings: settings)
        DisclosureGroup(isExpanded: $open) {
            if open {
                VStack(alignment: .leading, spacing: 12) {
                    if failed {
                        Text("未能完成检查。收起后重新打开可重试。")
                    } else if let report {
                        let updating = inspected != input
                        details(report)
                            .opacity(updating ? 0 : 1)
                            .allowsHitTesting(!updating)
                            .accessibilityHidden(updating)
                            .overlay(alignment: .topLeading) {
                                if updating { ProgressView("正在检查声明与本机开关…") }
                            }
                    } else {
                        ProgressView("正在检查声明与本机开关…")
                    }
                }
                .padding(.top, 8)
                .yueRevealTransition()
                .task(id: input) {
                    guard failed || inspected != input || report == nil else { return }
                    failed = false
                    do {
                        let value = try await Report.analyze(version, settings: settings)
                        try Task.checkCancellation()
                        if let filter, value.dependencyCounts[filter] == nil { self.filter = nil }
                        if let event, value.triggerCounts[event] == nil { self.event = nil }
                        report = value
                        inspected = input
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                YueSeal(systemImage: "list.bullet.rectangle", appearance: appearance, selected: open)
                VStack(alignment: .leading, spacing: 4) {
                    Text("脚本依赖与触发试算").font(.subheadline.weight(.semibold))
                    Text("核对助手、定时任务、工具和前端卡片。只读声明，不执行脚本。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(appearance.accent)
        .foregroundStyle(appearance.foreground)
        .padding(16)
        .yuePaper(appearance, selected: open)
        .accessibilityIdentifier("story.preset.dependencies")
        .sheet(item: $selected) { item in
            if let service, canEdit, item.version.scheduledTasks.indices.contains(item.index) {
                StoryPresetScheduleEditor(version: item.version, index: item.index, service: service,
                                          appearance: appearance, onSaved: onSaved)
            }
        }
    }

    @ViewBuilder private func details(_ value: Report) -> some View {
        let review = value.items.filter(\.needsReview).count
        let candidates = value.items.filter(\.automaticCandidate).count
        StoryWorkshopMetrics(appearance: appearance, items: [
            .init("声明", "\(value.items.count)"),
            .init("自动候选", "\(candidates)"),
            .init("建议核对", "\(review)", attention: review > 0)
        ])
        Text("自动触发只按声明和本机开关估算。这里不读取安装情况或执行日志。具体行为还受分支、外部资源和网页结构影响，不能确认脚本执行、模型响应或记忆写入。")
            .font(.caption).foregroundStyle(appearance.secondary)
        if let notice = value.logUploadNotice {
            Label(notice.explanation, systemImage: "hand.raised")
                .font(.caption).foregroundStyle(appearance.sealAccent)
                .accessibilityIdentifier("story.preset.dependencies.logUpload")
        } else if version.removedConnectionSettings {
            Text("导入时已移除连接配置。旧快照可能缺少日志上传声明，可重导同一文件核对。")
                .font(.caption).foregroundStyle(appearance.secondary)
        }
        if !version.hasSourceDocument {
            Text("旧快照可能缺少脚本和扩展信息。可重新导入相同的原始文件补齐。")
                .font(.caption).foregroundStyle(appearance.sealAccent)
        }
        if value.helperVariableCount > 0 {
            Text("预设级助手变量 \(value.helperVariableCount) 项。只统计导入结构，不显示变量值。").font(.caption)
        }
        if value.otherEnabledProcessors > 0 {
            Text("另有 \(value.otherEnabledProcessors) 组已开启的 SPreset 设置，未在此处识别处理路径。")
                .font(.caption).foregroundStyle(appearance.sealAccent)
        }
        DisclosureGroup("本机开关与修正入口") {
            VStack(alignment: .leading, spacing: 7) {
                Text("循环任务\(status(master)) · 工具调用\(status(toolMode)) · 虚拟请求桥\(status(bridge && !bypass))")
                Text("外部联网\(status(external)) · 块渲染\(status(render)) · 交互桥\(status(interactive))")
                Text("在剧场的「扩展与循环任务 → 预设任务」调整开关、模型和自动调用授权。已选模型仍需在本机有效。")
                Text("在酒馆工坊检查网络桥和工具权限。脚本可通过聊天接口处理请求。文本补全不支持工具，其他参数以所选模型协议能表达的内容为准。")
                Text("提示词可在下方的条目列表修正。剧场「本局剧情与推进 → 本局记忆」可预览单幕补记或一键批量整理待补记幕次。此操作不会重建第三方脚本的私有存档。")
            }
            .font(.caption).foregroundStyle(appearance.secondary).padding(.top, 6)
        }
        if value.items.contains(where: { $0.interval != nil }) {
            StoryPresetTriggerProbe(items: value.items, version: version, appearance: appearance)
        }
        if !value.items.isEmpty {
            let counts = value.dependencyCounts
            let triggers = value.triggerCounts
            if !triggers.isEmpty {
                Picker("按入口筛选", selection: $event) {
                    Text("所有入口").tag(Optional<Report.Trigger>.none)
                    ForEach(Report.Trigger.allCases.filter { triggers[$0] != nil }, id: \.self) { key in
                        Text("\(key.title) · \(triggers[key] ?? 0)").tag(Optional(key))
                    }
                }
                .pickerStyle(.menu)
            }
            if !counts.isEmpty {
                Picker("按依赖筛选", selection: $filter) {
                    Text("所有依赖").tag(Optional<Dependency>.none)
                    ForEach(Dependency.allCases.filter { counts[$0] != nil }, id: \.self) { key in
                        Text("\(key.title) · \(counts[key] ?? 0)").tag(Optional(key))
                    }
                }
                .pickerStyle(.menu)
            }
            Toggle("只看建议核对的声明", isOn: $reviewOnly).font(.subheadline)
            let visible = value.items.filter { item in
                (!reviewOnly || item.needsReview) && (filter.map { item.scan.dependencies.contains($0) } ?? true)
                    && (event.map { item.triggers.contains($0) } ?? true)
            }
            if visible.isEmpty {
                Button("没有匹配项，清除筛选") {
                    filter = nil
                    event = nil
                    reviewOnly = false
                }
                .buttonStyle(.bordered)
            }
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(visible) { item in
                    Divider()
                    DisclosureGroup {
                        content(item)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.needsReview ? "exclamationmark.circle" : "doc.text")
                                .foregroundStyle(item.needsReview ? appearance.sealAccent : appearance.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title(in: version)).font(.subheadline.weight(.medium))
                                Text(item.gates.isEmpty ? item.triggerText : item.gateText)
                                    .font(.caption)
                                    .foregroundStyle(item.needsReview ? appearance.sealAccent : appearance.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func status(_ value: Bool) -> String { value ? "已开" : "已关" }

    private func content(_ item: Report.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.triggers.isEmpty { Text("入口 · " + item.triggerText) }
            if item.triggers.contains(.boot) {
                Text(item.interval == nil ? "声明随宿主启动，不按消息计时。" : "声明随宿主启动，也按消息间隔判断。")
            } else if item.isButton {
                Text("声明按钮触发，不按消息计时。")
            }
            if item.buttonCount > 0 || item.scriptDataCount > 0 {
                Text("助手元数据 · 按钮 \(item.buttonCount) 项 · 脚本数据 \(item.scriptDataCount) 项")
            }
            if item.hasFallbackForm {
                Text("同时提供代码与表单。宿主优先读取代码，本次只分析该路径。")
            }
            if item.kind == .toolReference { Text("需同名工具另行注册，静态检查无法确认已注册。") }
            if item.kind == .template || item.requiresModelBinding || item.scan.dependencies.contains(.model) {
                Text((item.assignedModel ? "已选本机模型" : item.requiresModelBinding ? "需要绑定本机模型" : "未单独指定模型")
                     + " · 任务自动调用授权" + status(item.automaticModelCallsAllowed))
            }
            if let interval = item.interval { Text(interval.label) }
            let scan = item.scan
            if !scan.dependencies.isEmpty {
                Text("静态引用 · " + Dependency.allCases.filter(scan.dependencies.contains).map(\.title).joined(separator: "、"))
            }
            if !scan.apiNames.isEmpty { Text("识别到的接口名 · " + scan.apiNames.sorted().joined(separator: "、")) }
            ForEach(StoryPresetScriptScan.WriteScope.allCases.filter(scan.writeScopes.contains), id: \.self) { scope in
                Text(scope.note).foregroundStyle(appearance.sealAccent)
            }
            if !scan.eventNames.isEmpty { Text("引用的事件 · " + scan.eventNames.sorted().joined(separator: "、")) }
            if !scan.unmappedCalls.isEmpty {
                Text("未确认接口映射 · " + scan.unmappedCalls.sorted().joined(separator: "、"))
                    .foregroundStyle(appearance.sealAccent).textSelection(.enabled)
            }
            if !scan.libraryNames.isEmpty {
                StoryPresetLibraryHints(names: scan.libraryNames)
            }
            if item.hasGzipWrapper, version.scheduledTasks.indices.contains(item.index) {
                StoryHelperCompressedReferences(script: version.scheduledTasks[item.index])
            }
            if scan.hasIncompleteSyntax { Text("引号、注释或脚本结束标记可能不完整。") }
            if !external && !scan.dependencies.isDisjoint(with: [.network, .remoteModule, .pluginService]) {
                Text("已关闭外部联网。路径若需远端资源，会受本机网络设置限制。")
            }
            if scan.dependencies.contains(.dynamicCode) || scan.dependencies.contains(.unknownModule) {
                Text("动态生成代码或模块地址需在实际宿主核实。")
            }
            if item.kind == .display { Text("需要正则实际命中并渲染对应前端块。助手宿主中的接口在卡片内不一定可用。") }
            if canEdit, service != nil, !item.isButton, item.kind == .script || item.kind == .template {
                Button("修正触发条件") { selected = .init(version: version, index: item.index) }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.caption).foregroundStyle(appearance.secondary)
        .padding(.top, 6)
    }
}

@MainActor
private struct StoryHelperCompressedReferences: View {
    let script: StoryPresetScheduledTask
    @State private var expanded = false
    @State private var result: StoryPresetCompressedScan?
    @State private var failed = false

    var body: some View {
        DisclosureGroup("检查内嵌 gzip 脚本", isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    Text("仅在本机解压并查找已知名称。注释、备用路径和脚本自带的库也可能命中，无需据此逐个安装。")
                    if let result {
                        Text("已检查 \(result.decoded) 段 · 无法解读 \(result.unreadable) 段")
                        if result.decoded == 0 {
                            Text("仅支持单段、完整、直接写入引号的 gzip Base64 文本。")
                        } else if result.hostNames.isEmpty && result.browserNames.isEmpty && result.libraryNames.isEmpty {
                            Text("未找到清单里的名称，动态调用仍需核对。")
                        }
                        if !result.hostNames.isEmpty {
                            Text("宿主接口 · " + result.hostNames.sorted().joined(separator: "、"))
                        }
                        if !result.browserNames.isEmpty {
                            Text("浏览器能力 · " + result.browserNames.sorted().joined(separator: "、"))
                        }
                        if !result.libraryNames.isEmpty {
                            Text("压缩文本提及 · " + result.libraryNames.sorted().joined(separator: "、"))
                            Text("名称也可能来自注释或脚本自带的代码，不能据此判断缺少依赖。")
                                .foregroundStyle(.secondary)
                        }
                    } else if failed {
                        Text("检查中断，收起后重新展开可重试。")
                    } else {
                        ProgressView("正在本机检查压缩文本…")
                    }
                }
                .task(id: script) {
                    result = nil
                    failed = false
                    do {
                        let next = try await StoryPresetCompressedScan.analyze(script)
                        try Task.checkCancellation()
                        result = next
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
            }
        }
        .accessibilityIdentifier("story.preset.dependencies.gzip")
    }
}

@MainActor
private struct StoryPresetTriggerProbe: View {
    let items: [StoryPresetDependencyReport.Item]
    let version: StoryPresetVersion
    let appearance: LibraryAppearance
    @State private var previous = "0"
    @State private var side = 2

    var body: some View {
        DisclosureGroup("试算下一幕触发条件") {
            VStack(alignment: .leading, spacing: 8) {
                Text("每条任务分别按自身计数口径代入同一个已计数值。仅试算，不读取聊天、不启动模型。")
                    .font(.caption).foregroundStyle(appearance.secondary)
                TextField("此前已计入的消息数", text: $previous).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("此前已计入的消息数")
                Picker("本幕新增", selection: $side) {
                    Text("玩家").tag(0)
                    Text("角色").tag(1)
                    Text("双方").tag(2)
                    Text("隐藏").tag(3)
                }.pickerStyle(.segmented)
                if let count = Int(previous), count >= 0 {
                    ForEach(items) { item in
                        if let interval = item.interval {
                            let matches = interval.matches(previous: count, user: side == 0 || side == 2, reply: side == 1 || side == 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title(in: version)).font(.subheadline)
                                Text(interval.label).font(.caption).foregroundStyle(appearance.secondary)
                                Text(!matches ? "未到间隔" : item.automaticCandidate ? "到达间隔，仍需实际提交消息" : "到达间隔 · " + item.gateText)
                                    .font(.caption.weight(.medium)).foregroundStyle(appearance.accent)
                            }
                        }
                    }
                } else { Text("请输入非负整数。").font(.caption) }
            }.padding(.top, 8)
        }
    }
}

/// Classify references without executing either the preset or an imported library.
private struct StoryPresetLibraryHints: View {
    let names: Set<String>

    var body: some View {
        let supplied = names.filter(StoryTavernLibrary.providesInHost)
        let external = names.subtracting(supplied)
        if !supplied.isEmpty {
            Text("剧场已内置 · " + supplied.sorted().joined(separator: "、"))
        }
        if !external.isEmpty {
            Text("需核对来源 · " + external.sorted().joined(separator: "、"))
        }
    }
}
