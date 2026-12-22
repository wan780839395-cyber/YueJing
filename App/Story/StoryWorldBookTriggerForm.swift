import ReaderDomain
import SwiftUI

struct StoryWorldBookTriggerDraft {
    var triggers: StoryWorldBook.Triggers
    var messageDepth: Bool, label: String, secondary: String
    var position: StoryWorldBook.Position
    var destination: String
    var injectionDepth: Int, role: String, outlet: String
    var groups: String, weight: Int, types: String, level: Int
    var names: String, tags: String

    init(record: StoryWorldBookRecord?) {
        let source = record?.triggers ?? StoryWorldBook.Triggers()
        triggers = source
        messageDepth = source.messageDepth ?? false
        label = source.label ?? ""
        secondary = source.secondaryKeywords.joined(separator: "\n")
        position = record?.position ?? .beforeHistory
        destination = source.outletName != nil ? "outlet" : (source.injectionDepth == nil ? "relative" : "depth")
        injectionDepth = source.injectionDepth ?? 4
        role = source.injectionRole ?? "system"
        outlet = source.outletName ?? ""
        groups = source.effectiveScoringGroups.joined(separator: ", ")
        weight = source.groupWeight ?? 100
        types = source.generationTypes?.joined(separator: ", ") ?? ""
        names = source.filterNames?.joined(separator: "\n") ?? ""
        tags = source.filterTags?.joined(separator: "\n") ?? ""
        level = source.delayUntilRecursion == true ? source.recursionLevel ?? 1 : 0
    }

    var updatedTriggers: StoryWorldBook.Triggers {
        var updated = triggers
        updated.messageDepth = messageDepth
        updated.label = label.isEmpty ? nil : label
        if secondary != triggers.secondaryKeywords.joined(separator: "\n") {
            updated.secondaryKeywords = StoryWorldBook.splitKeywords(secondary)
        }
        updated.injectionDepth = destination == "depth" ? max(0, injectionDepth) : nil
        updated.injectionRole = destination == "depth" ? role : nil
        updated.outletName = destination == "outlet" ? outlet.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        updated.sticky = max(0, triggers.sticky)
        updated.delay = max(0, triggers.delay)
        updated.cooldown = max(0, triggers.cooldown)
        updated.probability = min(100, max(0, triggers.probability))
        if triggers.effectiveScoringGroups.joined(separator: ", ") != groups {
            let names = StoryWorldBook.splitKeywords(groups)
            updated.scoringGroups = names.isEmpty ? nil : names
            updated.scoringGroup = names.first
        }
        if weight != (triggers.groupWeight ?? 100) { updated.groupWeight = max(0, weight) }
        if types != (triggers.generationTypes?.joined(separator: ", ") ?? "") {
            updated.generationTypes = StoryWorldBook.splitKeywords(types)
        }
        if names != (triggers.filterNames?.joined(separator: "\n") ?? "") {
            updated.filterNames = StoryWorldBook.splitKeywords(names)
        }
        if tags != (triggers.filterTags?.joined(separator: "\n") ?? "") {
            updated.filterTags = StoryWorldBook.splitKeywords(tags)
        }
        if level != (triggers.delayUntilRecursion == true ? triggers.recursionLevel ?? 1 : 0) {
            updated.delayUntilRecursion = level > 0
            updated.recursionLevel = level > 0 ? level : nil
        }
        return updated
    }

    var excludeFilter: Bool {
        get { triggers.excludeFilter ?? false }
        set { triggers.excludeFilter = newValue }
    }
    var ignoreBudget: Bool {
        get { triggers.ignoreBudget ?? false }
        set { triggers.ignoreBudget = newValue }
    }
    var caseSensitive: Bool {
        get { triggers.caseSensitive ?? false }
        set { triggers.caseSensitive = newValue }
    }
    var matchWholeWords: Bool {
        get { triggers.matchWholeWords ?? false }
        set { triggers.matchWholeWords = newValue }
    }
    var useProbability: Bool {
        get { triggers.useProbability ?? true }
        set { triggers.useProbability = newValue }
    }
    var recursive: Bool {
        get { triggers.recursive ?? true }
        set { triggers.recursive = newValue }
    }
    var excludeRecursion: Bool {
        get { triggers.excludeRecursion ?? false }
        set { triggers.excludeRecursion = newValue }
    }
    var groupOverride: Bool {
        get { triggers.groupOverride ?? false }
        set { triggers.groupOverride = newValue }
    }
    var useGroupScoring: Bool {
        get { triggers.useGroupScoring ?? true }
        set { triggers.useGroupScoring = newValue }
    }
    var includeNames: Bool {
        get { triggers.includeNames ?? true }
        set { triggers.includeNames = newValue }
    }
    var matchPersona: Bool {
        get { triggers.matchPersona ?? false }
        set { triggers.matchPersona = newValue }
    }
    var matchDescription: Bool {
        get { triggers.matchDescription ?? false }
        set { triggers.matchDescription = newValue }
    }
    var matchPersonality: Bool {
        get { triggers.matchPersonality ?? false }
        set { triggers.matchPersonality = newValue }
    }
    var matchScenario: Bool {
        get { triggers.matchScenario ?? false }
        set { triggers.matchScenario = newValue }
    }
    var matchNote: Bool {
        get { triggers.matchNote ?? false }
        set { triggers.matchNote = newValue }
    }
    var matchCreatorNotes: Bool {
        get { triggers.matchCreatorNotes ?? false }
        set { triggers.matchCreatorNotes = newValue }
    }
}

@MainActor
struct StoryWorldBookTriggerForm: View {
    @Binding var draft: StoryWorldBookTriggerDraft
    let appearance: LibraryAppearance

    var body: some View {
        Section("落位") {
            Picker("位置类型", selection: $draft.destination) {
                Text("相对位置").tag("relative")
                Text("指定消息深度").tag("depth")
                Text("命名出口").tag("outlet")
            }
            if draft.destination == "depth" {
                number("深度", $draft.injectionDepth)
                Picker("消息角色", selection: $draft.role) {
                    Text("系统").tag("system")
                    Text("玩家").tag("user")
                    Text("助手").tag("assistant")
                }
            } else if draft.destination == "outlet" {
                TextField("出口名称", text: $draft.outlet)
                Text("使用 {{outlet::名称}} 在预设内引用该条目。").font(.caption)
            } else {
                Picker("落位", selection: $draft.position) {
                    Text("预设前").tag(StoryWorldBook.Position.beforePreset)
                    Text("预设后").tag(StoryWorldBook.Position.afterPreset)
                    Text("历史前").tag(StoryWorldBook.Position.beforeHistory)
                    Text("历史后").tag(StoryWorldBook.Position.afterHistory)
                }
            }
        }
        .listRowBackground(appearance.surface)

        Section("触发条件") {
            Toggle("匹配辅助关键词", isOn: $draft.triggers.selective)
            if draft.triggers.selective {
                TextField("辅助词可换行或用逗号分隔", text: $draft.secondary, axis: .vertical)
                Picker("匹配方式", selection: $draft.triggers.selectiveLogic) {
                    Text("至少一个").tag(0)
                    Text("不能全部出现").tag(1)
                    Text("都不能出现").tag(2)
                    Text("全部出现").tag(3)
                }
            }
            Toggle("区分大小写", isOn: $draft.caseSensitive)
            Toggle("整词匹配", isOn: $draft.matchWholeWords)
            Toggle("校验触发概率", isOn: $draft.useProbability)
            if draft.triggers.useProbability != false { number("触发概率（%）", $draft.triggers.probability) }
            TextField("生成类型，留空适用全部", text: $draft.types, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("例如 normal、continue、swipe，用逗号分隔。").font(.caption)
            Toggle("不占用世界书预算", isOn: $draft.ignoreBudget)
            if draft.ignoreBudget {
                Text("仍受实际模型上下文限制。").font(.caption)
            }
        }
        .listRowBackground(appearance.surface)

        Section("递归与计时") {
            Toggle("允许递归", isOn: $draft.recursive)
            if draft.triggers.recursive != false {
                Toggle(draft.messageDepth ? "不触发其他条目" : "不接受递归触发", isOn: $draft.triggers.preventRecursion)
                Toggle(draft.messageDepth ? "不接受递归触发" : "不触发其他条目", isOn: $draft.excludeRecursion)
                number("递归延迟层级（0 关闭）", $draft.level)
            }
            number("延迟", $draft.triggers.delay)
            number("持续", $draft.triggers.sticky)
            number("冷却", $draft.triggers.cooldown)
        }
        .listRowBackground(appearance.surface)

        Section("角色筛选") {
            TextField("角色名，留空不限", text: $draft.names, axis: .vertical)
            TextField("角色标签，留空不限", text: $draft.tags, axis: .vertical)
            if !draft.names.isEmpty || !draft.tags.isEmpty {
                Toggle("排除匹配的角色", isOn: $draft.excludeFilter)
                Text("角色名或标签符合任一项即可，多个值用换行或逗号分隔。").font(.caption)
            }
        }
        .listRowBackground(appearance.surface)

        Section("分组与匹配来源") {
            TextField("互斥组名，用逗号分隔", text: $draft.groups)
            if !draft.groups.isEmpty {
                number("组内权重", $draft.weight)
                Toggle("优先纳入", isOn: $draft.groupOverride)
                Toggle("按关键词计分", isOn: $draft.useGroupScoring)
            }
            if draft.messageDepth {
                Toggle("匹配消息中的角色名", isOn: $draft.includeNames)
                Toggle("匹配玩家身份", isOn: $draft.matchPersona)
                Toggle("匹配角色描述", isOn: $draft.matchDescription)
                Toggle("匹配角色性格", isOn: $draft.matchPersonality)
                Toggle("匹配场景", isOn: $draft.matchScenario)
                Toggle("匹配角色深度提示", isOn: $draft.matchNote)
                Toggle("匹配作者备注", isOn: $draft.matchCreatorNotes)
            }
        }
        .listRowBackground(appearance.surface)
    }

    private func number(_ name: String, _ value: Binding<Int>) -> some View {
        LabeledContent(name) {
            TextField("0", value: value, format: .number)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numberPad)
        }
    }
}
