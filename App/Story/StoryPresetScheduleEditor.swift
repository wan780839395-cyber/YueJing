import SwiftUI
import ReaderDomain

@MainActor
struct StoryPresetScheduleEditor: View {
    let version: StoryPresetVersion
    let index: Int
    let service: LibraryService
    let appearance: LibraryAppearance
    let onSaved: (StoryPresetVersion) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var interval: String
    @State private var timing: String
    @State private var floor: String
    @State private var saving = false
    @State private var failed = false

    init(version: StoryPresetVersion, index: Int, service: LibraryService,
         appearance: LibraryAppearance, onSaved: @escaping (StoryPresetVersion) -> Void) {
        self.version = version
        self.index = index
        self.service = service
        self.appearance = appearance
        self.onSaved = onSaved
        let task = version.scheduledTasks[index]
        _interval = State(initialValue: String(task.interval))
        let when = task.triggerTiming.lowercased()
        _timing = State(initialValue: when == "after_assistant" ? "after_ai" : when)
        let source: String
        switch task.floorType.lowercased() {
        case "all", "both", "message", "": source = "all"
        case "player", "user", "human": source = "user"
        case "ai", "assistant", "char", "character": source = "assistant"
        default: source = ""
        }
        _floor = State(initialValue: source)
    }

    private var corrected: StoryPresetScheduledTask? {
        guard let n = Int(interval) else { return nil }
        return version.scheduledTasks[index].correctingSchedule(every: n, floor: floor, timing: timing)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("按可见消息计时") {
                    Text(version.scheduledTasks[index].name)
                    Picker("触发时机", selection: $timing) {
                        if !["after_ai", "after_user", "any_message"].contains(timing) {
                            Text("请选择消息事件").tag(timing)
                        }
                        Text("任一消息后").tag("any_message")
                        Text("玩家发言后").tag("after_user")
                        Text("角色回复后").tag("after_ai")
                    }
                    Picker("计数对象", selection: $floor) {
                        if floor.isEmpty { Text("请选择计数对象").tag("") }
                        Text("跟随触发时机").tag("all")
                        Text("玩家消息").tag("user")
                        Text("角色消息").tag("assistant")
                    }
                    HStack {
                        Text("间隔")
                        TextField("正整数", text: $interval)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                        Text("条")
                    }
                    if corrected == nil {
                        Text("请填写正整数并选择一致的触发时机和计数对象。")
                            .font(.footnote).foregroundStyle(appearance.sealAccent)
                    }
                }
                Section("保存范围") {
                    Text("修改会影响使用这份预设的对话。保留任务开关、脚本、模型绑定和现有调用授权。保存时不会执行任务。")
                    if version.scheduledTasks[index].presetStart {
                        Text("保留原有随预设启动的设置，之后也会按新间隔判断。")
                    } else if ["app_ready", "plugin_init", "chat_changed"].contains(version.scheduledTasks[index].triggerTiming) {
                        Text("保存后，原来的加载事件会改为按消息计时。")
                    }
                    Text("已获授权的自动任务在之后满足条件时可能产生模型用量。")
                }
                if failed {
                    Text("未保存。请重新打开最新预设后再试。").foregroundStyle(appearance.sealAccent)
                }
            }
            .navigationTitle("修正触发条件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(saving || corrected == nil || floor.isEmpty)
                }
            }
            .interactiveDismissDisabled(saving)
        }
        .tint(appearance.accent)
    }

    private func save() {
        guard let corrected, !saving, !floor.isEmpty else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            var updated = version
            updated.scheduledTasks[index] = corrected
            do {
                let saved = try await service.editStoryPreset(updated, replacing: version)
                onSaved(saved)
                dismiss()
            } catch { failed = true }
        }
    }
}
