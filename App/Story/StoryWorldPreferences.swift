import Foundation
import ReaderDomain
import SwiftUI

struct StoryWorldPreferences: View {
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @State private var showAdvanced = false

    var body: some View {
        Form {
            Section {
                Toggle("更新人物档案",isOn:$settings.people)
                Toggle("人物和约定参与剧情",isOn:$settings.storytelling)
                Toggle("逐幕记录形象变化",isOn:$settings.visualContinuity)
                Toggle("推进世界时间与约定",isOn:$settings.world)
            } header: { Text("基础记录") } footer: {
                Text("日常换装、伤势和外貌变化自动写进当前镜头，不影响已有定妆照。")
            }
            .listRowBackground(appearance.surface)

            Section {
                Picker("场外人物活跃度",selection:$settings.activity) {
                    ForEach(StoryWorldActivity.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                Text(activityExplanation).font(.footnote).foregroundStyle(appearance.secondary)
                Picker("场外推演节奏", selection: $settings.worldEvolutionInterval) {
                    ForEach(StoryWorldSettings.evolutionIntervalOptions, id: \.turns) { option in
                        Text(option.title).tag(option.turns)
                    }
                }
                .accessibilityIdentifier("story.world.evolutionInterval")
                Toggle("场外推演独立请求", isOn: $settings.separateWorldInference)
                    .accessibilityIdentifier("story.world.separatePipeline")
            } header: { Text("场外世界推演") } footer: {
                Text("默认每 5 幕独立推演一次场外动向，不与人物审核混用。")
            }
            .listRowBackground(appearance.surface)

            Section {
                DisclosureGroup("高级选项（日历、字段复用与自定义提示词）", isExpanded: $showAdvanced) {
                    NavigationLink {
                        StoryWorldRules(settings:$settings, appearance:appearance)
                    } label: {
                        Label("复用预设场记与插件变量", systemImage: "text.badge.checkmark")
                    }
                    StoryWorldIntegerField(title:"一年天数",value:$settings.daysPerYear,minimum:1)
                    StoryWorldIntegerField(title:"一月天数",value:$settings.daysPerMonth,minimum:1)
                    StoryWorldIntegerField(title:"一天小时数",value:$settings.hoursPerDay,minimum:1)
                    StoryWorldInstruction(title:"定妆预设提示词",value:$settings.portraitPrompt, appearance:appearance)
                    StoryWorldInstruction(title:"人物补全提示词",value:$settings.peoplePrompt, appearance:appearance)
                    StoryWorldInstruction(title:"世界推演提示词",value:$settings.worldPrompt, appearance:appearance)
                    StoryWorldInstruction(title:"世界书整理提示词",value:$settings.worldBookPrompt, appearance:appearance)
                }
            } footer: {
                Text("自定义提示词留空即沿用默认，剧情日历仅影响后续时间跨度换算。")
            }
            .listRowBackground(appearance.surface)
        }
        .scrollDismissesKeyboard(.interactively)
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("人物与推演")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var activityExplanation: String {
        switch settings.activity {
        case .light: "重要时间跳跃、重逢和约定到期时再处理。"
        case .dynamic: "有时间流逝或关键事件时，推进有目标的场外人物。"
        case .autonomous: "一并推进势力动向与事件链，沿用此前结果。"
        }
    }
}

struct StoryWorldRules: View {
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @State private var showMapping = false

    var body: some View {
        Form {
            Section {
                Toggle("读取预设小总结和场记",isOn:$settings.extraction.presetSummaries)
                Toggle("复用本分支插件变量",isOn:$settings.extraction.pluginVariables)
                Toggle("从正文识别明确变化",isOn:$settings.extraction.narration)
            } header: { Text("自动复用来源") } footer: {
                Text("优先复用已输出内容，不会向正文注入额外摘要指令，也不覆盖插件变量。")
            }
            .listRowBackground(appearance.surface)

            Section {
                DisclosureGroup("自定义标签与字段映射", isExpanded: $showMapping) {
                    StoryWorldInstruction(title:"场记标签",value:$settings.extraction.tags, appearance:appearance)
                    StoryWorldInstruction(title:"场记字段映射",value:$settings.extraction.fields, appearance:appearance)
                    StoryWorldInstruction(title:"插件变量路径映射",value:$settings.extraction.variables, appearance:appearance)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("可用目标字段").font(.footnote.weight(.medium))
                        Text("time 时间 · weather 天气 · location 地点 · present 在场人物 · items 物品 · summary 事件链 · snapshot 状态 · closing 定格 · elapsed 时长 · elapsedMinutes 分钟数 · people 人物 · appointments 约定 · reports 见闻 · rumors 传闻")
                            .font(.caption.monospaced())
                            .foregroundStyle(appearance.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("标签用逗号分隔；映射每行一条，例如「所在城市=location」。")
            }
            .listRowBackground(appearance.surface)
        }
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("复用现有信息")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StoryWorldInstruction: View {
    let title: String
    @Binding var value: String
    let appearance: LibraryAppearance
    var body: some View {
        NavigationLink {
            StoryWorldTextEditor(title:title, value:$value, appearance:appearance)
        } label: {
            LabeledContent(title,value:value.isEmpty ? "默认" : "已自定义")
        }
    }
}

/// Keep typing local so a long prompt doesn't encode every other setting or
/// trigger a redraw of the world overview on each change of the input method.
private struct StoryWorldTextEditor: View {
    let title: String
    @Binding var value: String
    let appearance: LibraryAppearance
    @State private var draft: String
    @Environment(\.scenePhase) private var scenePhase

    init(title: String, value: Binding<String>, appearance: LibraryAppearance) {
        self.title = title
        _value = value
        self.appearance = appearance
        _draft = State(initialValue:value.wrappedValue)
    }

    var body: some View {
        TextEditor(text:$draft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding()
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of:scenePhase) { phase in
                if phase == .background { save() }
            }
            .onDisappear { save() }
    }

    private func save() {
        if value != draft { value = draft }
    }
}

struct StoryWorldBudget: View {
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @State private var policy = StoryTaskPolicy.load()
    @State private var saving: Task<Void,Never>?
    @State private var showAdvancedLimits = false

    var body: some View {
        Form {
            Section {
                Picker("方式",selection:$settings.strategy) {
                    ForEach(StoryWorldStrategy.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story.world.strategy")
            } header: { Text("工作模式") } footer: { Text(strategyDetail) }
            .listRowBackground(appearance.surface)

            automaticTasks
            StoryWorldModelOptions(settings:$settings, appearance:appearance)

            Section {
                DisclosureGroup("高级限制（每幕预算、并发与超时）", isExpanded: $showAdvancedLimits) {
                    StoryWorldOptionalLimit(title:"限制每幕自动文字次数",unit:"文字上限",value:$policy.textBudget,initial:1)
                    StoryWorldOptionalLimit(title:"限制每幕自动图片次数",unit:"图片上限",value:$policy.imageBudget,initial:1)
                    StoryWorldIntegerField(title:"最大并发数",value:$policy.simultaneous,minimum:1)
                    StoryWorldOptionalLimit(title:"自定请求超时",unit:"超时秒数",value:$policy.timeoutSeconds,initial:120,minimum:1)
                    StoryWorldIntegerField(title:"额外重试次数",value:$policy.retries,minimum:0)
                }
            } footer: {
                Text("仅影响自动后台任务；正文对话、手动重试和插件请求不受此限。")
            }
            .listRowBackground(appearance.surface)
        }
        .scrollDismissesKeyboard(.interactively)
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("模型与策略")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:policy) { value in
            // A second edit must not reach the scheduler before the previous one.
            let earlier = saving
            saving = Task {
                await earlier?.value
                await StoryTaskScheduler.shared.configure(value)
            }
        }
    }

    private var automaticTasks: some View {
        Section {
            Toggle("允许自动辅助文字请求",isOn:$policy.automaticText)
                .accessibilityIdentifier("story.world.automaticText")
            if settings.strategy != .lean {
                Toggle("按需补全新人物",isOn:$settings.automaticPeople)
                    .accessibilityIdentifier("story.world.automaticPeople")
                Toggle("按需推演场外事件",isOn:$settings.automaticWorld)
                    .accessibilityIdentifier("story.world.automaticWorld")
            }
            StoryWorldAnalysisPreferences()
        } header: { Text("自动辅助开关") } footer: {
            if !policy.automaticText {
                Text("自动文字请求已关闭，手动补全和本地整理仍可用。")
            } else if policy.textBudget == 0 {
                Text("每幕文字上限为 0，调高预算后自动任务才会发送。")
            } else if settings.strategy != .lean && !settings.enabled {
                Text("人物补全和世界推演需先开启「启用世界与场记」。")
            } else {
                Text("需要临时暂停时，可在「后台任务」里一键暂停本局。")
            }
        }
        .listRowBackground(appearance.surface)
    }

    private var strategyDetail: String {
        switch settings.strategy {
        case .lean:
            "人物和世界只做本地整理，不自动调用文字模型。"
        case .balanced:
            "同幕的阶段整理、人物补全和世界推演在条件一致时合并为一次请求，省时省额度。"
        case .independent:
            "为不同辅助任务分别指定已保存的文字模型。"
        }
    }
}

/// Same switches as the workshop. Do not copy the template or introduce a second interval.
private struct StoryWorldAnalysisPreferences: View {
    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var enabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var interval = StoryRecurringAnalysisSettings.defaultInterval

    var body: some View {
        Toggle("自动阶段整理",isOn:$enabled)
            .accessibilityIdentifier("story.world.recurring")
        if enabled {
            Picker("整理间隔",selection:Binding(
                get: { StoryRecurringAnalysisSettings.normalizedInterval(interval) },
                set: { interval = $0 }
            )) {
                ForEach(StoryRecurringAnalysisSettings.intervalOptions,id:\.self) { value in
                    Text("每 \(value) 幕").tag(value)
                }
            }
        }
    }
}

/// Project the vault into display data off the main actor. Never retain credentials,
/// endpoints or a complete runtime configuration in the settings hierarchy.
private struct StoryWorldModelOverview: Sendable {
    struct Choice: Identifiable, Sendable {
        let id: UUID
        let label: String
    }

    let profiles: [Choice]?
    let daily: String
    let stage: String

    static func description(_ configuration: StoryModelConfiguration) -> String {
        let consent = configuration.directStorySend ? "已授权" : "需确认"
        return "\(configuration.model) · \(consent)"
    }

    static func read() async -> Self {
        let profiles = try? StoryModelVault.listProfiles().filter { $0.role != .image }.map {
            Choice(id:$0.id, label:"\($0.name) · \($0.model)")
        }
        let daily: String
        do {
            if let summary = try StoryModelVault.loadSummaryConfiguration() {
                daily = "摘要/任务 · \(description(summary))"
            } else if let chat = try StoryModelVault.load() {
                daily = "跟随主对话 · \(description(chat))"
            } else {
                daily = "未配置文字模型"
            }
        } catch {
            daily = "暂时无法读取模型"
        }
        let stage: String
        if let id = StoryFeatureModelRouting.profileID(for:.stageSummary) {
            if let selected = try? StoryModelVault.loadConfiguration(forProfileID:id) {
                stage = "单独指定 · \(description(selected))"
            } else {
                stage = "指定档案不可用"
            }
        } else {
            stage = "跟随默认辅助模型"
        }
        return Self(profiles:profiles, daily:daily, stage:stage)
    }
}

private struct StoryWorldModelOptions: View {
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @State private var overview: StoryWorldModelOverview?
    @State private var presentingModels = false
    @State private var revision = 0

    var body: some View {
        Section {
            Button {
                presentingModels = true
            } label: {
                Label("管理模型与授权",systemImage:"slider.horizontal.3")
            }
            .accessibilityIdentifier("story.world.manageModels")
            .sheet(isPresented:$presentingModels, onDismiss:{ revision &+= 1 }) {
                StoryModelConfigSheet(appearance:appearance) { _ in }
                    .preferredColorScheme(appearance.controlColorScheme)
            }
            .task(id:revision) {
                let value = await StoryWorldModelOverview.read()
                if !Task.isCancelled { overview = value }
            }
            if let overview {
                route("默认辅助模型",detail:overview.daily)
                route("阶段整理",detail:overview.stage)
            } else {
                ProgressView("读取当前模型")
            }
        } header: { Text("当前文字模型") }
        .listRowBackground(appearance.surface)

        if settings.strategy == .independent {
            Section {
                if let overview {
                    if let profiles = overview.profiles {
                        profile("人物补全",selected:$settings.peopleProfile,profiles:profiles)
                        profile("世界推演",selected:$settings.worldProfile,profiles:profiles)
                        profile("世界书整理",selected:$settings.worldBookProfile,profiles:profiles)
                        if profiles.isEmpty {
                            Text("还没有已保存的文字档案，可在上方添加。")
                                .font(.footnote).foregroundStyle(appearance.secondary)
                        }
                    } else {
                        Text("暂时无法读取模型档案，原选择已保留。").foregroundStyle(appearance.secondary)
                    }
                }
            } header: { Text("按任务指定模型") }
            .listRowBackground(appearance.surface)
        }
    }

    private func route(_ title: String, detail: String) -> some View {
        VStack(alignment:.leading, spacing:3) {
            Text(title).font(.subheadline.weight(.medium))
            Text(verbatim:detail).font(.footnote).foregroundStyle(appearance.secondary)
        }
        .accessibilityElement(children:.combine)
    }

    private func profile(_ title: String, selected: Binding<UUID?>, profiles: [StoryWorldModelOverview.Choice]) -> some View {
        Picker(title,selection:selected) {
            Text("跟随摘要或正文").tag(nil as UUID?)
            ForEach(profiles) { item in Text(verbatim:item.label).tag(Optional(item.id)) }
            if let id = selected.wrappedValue, !profiles.contains(where: { $0.id == id }) {
                Text("原档案不可用").tag(Optional(id))
            }
        }
    }
}

private struct StoryWorldOptionalLimit: View {
    let title: String
    let unit: String
    @Binding var value: Int?
    let initial: Int
    var minimum: Int = 0
    var body: some View {
        Toggle(title,isOn:Binding(get: { value != nil }, set: { value = $0 ? initial : nil }))
        if value != nil {
            StoryWorldIntegerField(title:unit, value:Binding(get:{ value ?? initial },set:{ value = $0 }),minimum:minimum)
        } else {
            Text(minimum == 0 ? "不限次数" : "跟随服务设置").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct StoryWorldIntegerField: View {
    let title: String
    @Binding var value: Int
    let minimum: Int
    @State private var edit = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            LabeledContent(title) {
                TextField(title,text:$edit)
                    .multilineTextAlignment(.trailing).keyboardType(.numberPad).focused($editing)
                    .accessibilityLabel(title)
            }
            if editing && (Int(edit) ?? Int.min) < minimum {
                Text("请输入不小于 \(minimum) 的整数。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { edit = String(value) }
        .onChange(of:value) { next in if !editing { edit = String(next) } }
        .onChange(of:edit) { text in if let n = Int(text), n >= minimum { value = n } }
        .onChange(of:editing) { active in if !active { edit = String(value) } }
    }
}
