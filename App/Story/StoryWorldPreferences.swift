import Foundation
import ReaderDomain
import SwiftUI

struct StoryWorldPreferences: View {
    @Binding var settings: StoryWorldSettings
    var body: some View {
        Form {
            Section {
                Toggle("更新人物档案",isOn:$settings.people)
                Toggle("人物和约定参与剧情",isOn:$settings.storytelling)
                Toggle("逐幕记录形象变化",isOn:$settings.visualContinuity)
                Toggle("推进世界时间与约定",isOn:$settings.world)
            } footer: {
                Text("日常换装、白发、伤势和外貌年龄变化写进当前镜头。整个人换了身体，才会问你要不要另定一张。")
            }
            Section {
                Picker("活跃度",selection:$settings.activity) {
                    ForEach(StoryWorldActivity.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                Text(activityExplanation).font(.footnote).foregroundStyle(.secondary)
            } header: { Text("场外人物") }
              footer: { Text("提高活跃度不会增加你的请求预算。是否使用辅助模型在「请求策略与模型」里单独选择。") }
            Section {
                StoryWorldIntegerField(title:"一年天数",value:$settings.daysPerYear,minimum:1)
                StoryWorldIntegerField(title:"一月天数",value:$settings.daysPerMonth,minimum:1)
                StoryWorldIntegerField(title:"一天小时数",value:$settings.hoursPerDay,minimum:1)
            } header: { Text("剧情日历") }
              footer: { Text("用于换算之后出现的时间跨度，不改写已发生的历史。时辰按两小时，刻钟按十五分钟换算。") }
            Section {
                StoryWorldInstruction(title:"定妆预设",value:$settings.portraitPrompt)
            } footer: {
                Text("可自定身份照的取景、姿态、光线和背景。留空沿用默认半身像。只在下次定妆时使用，已有照片和剧情插图不变。")
            }
            Section {
                StoryWorldInstruction(title:"人物补全",value:$settings.peoplePrompt)
                StoryWorldInstruction(title:"世界推演",value:$settings.worldPrompt)
                StoryWorldInstruction(title:"世界书整理",value:$settings.worldBookPrompt)
            } header: { Text("补充偏好") }
              footer: { Text("只在对应辅助请求里使用。留空沿用默认方式，返回格式由阅境处理。") }
        }
        .navigationTitle("人物与世界")
        .navigationBarTitleDisplayMode(.inline)
    }
    private var activityExplanation: String {
        switch settings.activity {
        case .light: "重要时间跳跃、重逢和约定到期时再处理。"
        case .dynamic: "有剧情时间流逝或关键事件时，考虑有目标的人物。"
        case .autonomous: "也考虑与势力有关的场外人物及事件链，沿用之前的行动结果。"
        }
    }
}

struct StoryWorldRules: View {
    @Binding var settings: StoryWorldSettings

    var body: some View {
        Form {
            Section {
                Toggle("读取预设小总结和场记",isOn:$settings.extraction.presetSummaries)
                Toggle("复用本分支插件变量",isOn:$settings.extraction.pluginVariables)
                Toggle("从正文识别明确变化",isOn:$settings.extraction.narration)
            } footer: {
                Text("复用已经输出的内容。正文不会额外收到摘要指令，也不会覆盖插件变量。")
            }
            Section {
                StoryWorldInstruction(title:"场记标签",value:$settings.extraction.tags)
                StoryWorldInstruction(title:"场记字段映射",value:$settings.extraction.fields)
                StoryWorldInstruction(title:"插件变量路径映射",value:$settings.extraction.variables)
            } header: { Text("提取规则") }
              footer: {
                Text("标签用逗号分隔，不写尖括号。每行一条映射，例如「所在城市=location」「stat_data.世界.天气=weather」。只映射玩家已知的公开字段。")
            }
            Section("可用字段") {
                Text("time · 时间\nweather · 天气\nlocation · 当前地点\npresent · 完整在场名单\nitems · 道具位置\nsummary · 事件链\nsnapshot · 人物状态\nclosing · 最后定格\nelapsed · 已经过的时长\nelapsedMinutes · 已经过的分钟数\npeople · 人物数组\nappointments · 约定数组\nreports · 见闻\nrumors · 传闻")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle("复用现有信息")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StoryWorldInstruction: View {
    let title: String
    @Binding var value: String
    var body: some View {
        NavigationLink {
            StoryWorldTextEditor(title:title, value:$value)
        } label: {
            LabeledContent(title,value:value.isEmpty ? "默认" : "自定义")
        }
    }
}

/// Keep typing local so a long prompt doesn't encode every other setting or
/// trigger a redraw of the world overview on each change of the input method.
private struct StoryWorldTextEditor: View {
    let title: String
    @Binding var value: String
    @State private var draft: String
    @Environment(\.scenePhase) private var scenePhase

    init(title: String, value: Binding<String>) {
        self.title = title
        _value = value
        _draft = State(initialValue:value.wrappedValue)
    }

    var body: some View {
        TextEditor(text:$draft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding()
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

    var body: some View {
        Form {
            Section {
                Picker("方式",selection:$settings.strategy) {
                    ForEach(StoryWorldStrategy.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story.world.strategy")
            } header: { Text("请求策略") } footer: { Text(strategyDetail) }
            StoryWorldModelOptions(settings:$settings, appearance:appearance)
            automaticTasks
            StoryWorldAnalysisPreferences()
            Section {
                StoryWorldOptionalLimit(title:"限制每幕自动辅助文字请求次数",unit:"文字请求上限",value:$policy.textBudget,initial:1)
                StoryWorldOptionalLimit(title:"限制每幕自动插图与定妆总次数",unit:"图片请求上限",value:$policy.imageBudget,initial:1)
            } header: { Text("每个分支 · 每幕预算") } footer: {
                Text("文字上限设为 1，每幕最多自动请求一次。合并三项也只用一次，分开发送和重试各占一次。填 0 暂停该类自动请求。正文、手动确认和插件自行发送的请求另计。")
            }
            Section {
                StoryWorldIntegerField(title:"最大并发数",value:$policy.simultaneous,minimum:1)
                StoryWorldOptionalLimit(title:"自定辅助请求超时",unit:"超时秒数",value:$policy.timeoutSeconds,initial:120,minimum:1)
                StoryWorldIntegerField(title:"额外重试次数",value:$policy.retries,minimum:0)
            } header: { Text("辅助任务") }
              footer: { Text("默认不重发。开启后仅自动文字辅助在连接未建立或服务临时不可用时重试。不会重播中断的正文、已出图请求或被拒绝的内容。") }
        }
        .scrollDismissesKeyboard(.interactively)
        .storyToolSurface(appearance)
        .navigationTitle("请求策略与模型")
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
        } header: { Text("自动任务") } footer: {
            VStack(alignment:.leading, spacing:5) {
                if !policy.automaticText {
                    Text("自动文字请求已关闭。各项偏好会保留，手动预览和本地整理仍可用。")
                } else if policy.textBudget == 0 {
                    Text("本幕文字上限为 0。调整下方预算后，已开启的任务才能自动发送。")
                } else {
                    Text("只在有需要且模型已授权时自动发送。想临时停下来，可在「请求队列」暂停本局。")
                }
                if settings.strategy != .lean {
                    if !settings.enabled {
                        Text("人物补全和世界推演需要先开启「世界与场记」。")
                    } else if !settings.people || !settings.world {
                        Text("在「人物与世界」开启对应的档案更新或世界推进后，相应的自动任务才会生效。")
                    }
                }
            }
        }
    }

    private var strategyDetail: String {
        switch settings.strategy {
        case .lean:
            "人物和世界只做本地整理，不自动调用文字模型。阶段整理和专业导演有各自的开关。"
        case .balanced:
            "同幕的阶段整理、人物补全和世界推演，模型档案、授权和知情范围一致时可以合成一次请求。自定义模板、幕后内容或容量不足时会分开处理，预算不够时可顺延。"
        case .independent:
            "为不同任务分别选用已保存的文字模型。每次自动请求都要满足对应的开关、授权和预算。"
        }
    }
}

/// Same switches as the workshop. Do not copy the template or introduce a second interval.
private struct StoryWorldAnalysisPreferences: View {
    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var enabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var interval = StoryRecurringAnalysisSettings.defaultInterval

    var body: some View {
        Section {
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
        } header: { Text("摘要与世界书") } footer: {
            Text("和工坊的「后台剧情分析」共用设置。自定义分析提示词仍在工坊编辑。开启后也受自动文字开关和每幕预算限制。")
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
        let consent = configuration.directStorySend ? "已授权直接发送" : "未授权直接发送"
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
                daily = "跟随本次正文 · 默认 \(description(chat))"
            } else {
                daily = "未配置摘要或默认正文模型"
            }
        } catch {
            daily = "暂时无法读取当前文字模型"
        }
        let stage: String
        if let id = StoryFeatureModelRouting.profileID(for:.stageSummary) {
            if let selected = try? StoryModelVault.loadConfiguration(forProfileID:id) {
                stage = "单独指定 · \(description(selected))"
            } else {
                stage = "指定的阶段摘要档案不可用"
            }
        } else {
            stage = "跟随摘要或本次正文模型"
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
        } header: { Text("当前文字模型") } footer: {
            Text("日常辅助可沿用「摘要/任务」，未设置时按知情范围跟随正文。「功能模型分流」里的「阶段摘要」只作用于阶段整理。")
            if settings.strategy != .independent {
                Text("场外事件复杂时，可切到「独立」，专门为世界推演选择已有档案。")
            }
        }
        if settings.strategy == .independent {
            Section {
                if let overview {
                    if let profiles = overview.profiles {
                        profile("人物补全",selected:$settings.peopleProfile,profiles:profiles)
                        profile("世界推演",selected:$settings.worldProfile,profiles:profiles)
                        profile("世界书整理",selected:$settings.worldBookProfile,profiles:profiles)
                        if profiles.isEmpty {
                            Text("还没有已保存的文字档案，可在「管理模型与授权」中添加。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("暂时无法读取模型档案，原选择已保留。").foregroundStyle(.secondary)
                    }
                }
            } header: { Text("独立文字模型") } footer: {
                Text("复杂的场外推演可以单独选择模型，其余任务继续跟随默认。切换策略不会替你改选模型或开启直接发送。")
            }
        }
    }

    private func route(_ title: String, detail: String) -> some View {
        VStack(alignment:.leading, spacing:4) {
            Text(title).font(.subheadline.weight(.medium))
            Text(verbatim:detail).font(.footnote).foregroundStyle(.secondary)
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
