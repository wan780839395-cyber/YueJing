import ReaderDomain
import SwiftUI

/// Device-local sharing preferences. Only the original archive actor reads
/// an imported card. The browser receives a separate per-member projection.
@MainActor
struct StoryCardExtensionSheet: View {
    typealias Access = StoryCardExtensionAccess

    let session: StorySession
    let locked: Bool
    let applied: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access: Access?
    @State private var preview: [String: String] = [:]
    @State private var choices: [String: Access.Mode] = [:]
    @State private var sharesPortrait = false
    @State private var added = Set<String>()
    @State private var newName = ""
    @State private var notice: String?
    @State private var ready = false

    private var names: [String] {
        Set(preview.keys).union(choices.keys).union(added).sorted()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("当前讲者 · " + session.characterName)
                    Text("选中的字段会提供给本局常驻网页里的所有已授权插件和脚本，包括它们加载的共享库。只选择你了解的项目。")
                    Text("只读允许插件获取内容。允许修改时，写入仅保存在本局的这个角色下。切换讲者、另开分支后需单独选择。")
                }
                .font(.subheadline)
                if let notice { Text(notice).foregroundStyle(.secondary) }
                if !ready {
                    ProgressView("正在核对本机原卡")
                } else if let access {
                    if let sourceID = access.sourceID {
                        Section {
                            HStack {
                                StoryCardPortrait(id: sourceID)
                                Toggle("分享当前角色卡缩略图", isOn: $sharesPortrait)
                                    .disabled(locked)
                            }
                        } footer: {
                            Text("插件可读取重新编码的缩略图。只分享这一位角色的图片，不附带原卡文件和隐藏字段。允许外网时，脚本可能将图像发往站外。")
                        }
                    }
                    Section {
                        ForEach(names, id: \.self) { key in
                            field(key)
                        }
                        if names.isEmpty { Text("原卡没有可分享的额外字段。") }
                    } header: {
                        Text("原卡和本局插件数据")
                    } footer: {
                        Text("预览优先显示本局副本。撤销分享保留副本，已被插件读取的内容无法追回。内置世界书、正则和助手脚本仍在各自的设置处管理。")
                    }
                    Section {
                        TextField("字段名", text: $newName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("添加空字段") {
                            let key = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard Access.canShare(key), !names.contains(key) else {
                                notice = "字段已存在或由其他功能单独管理。请核对名称。"
                                return
                            }
                            added.insert(key)
                            newName = ""
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } header: {
                        Text("插件需要新建字段时")
                    } footer: {
                        Text("请按插件要求准确填写名称，区分大小写。只在允许修改后，插件才能保存新值。")
                    }
                    if locked { Text("本轮操作结束后才可更改分享范围。") }
                    Button("撤销本角色全部分享", role: .destructive) { save([:], portrait: false) }
                        .disabled(locked || (access.modes.isEmpty && !access.sharesPortrait))
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("角色卡插件数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存选择") { save(choices, portrait: sharesPortrait) }
                        .disabled(locked || access == nil || !ready)
                        .accessibilityIdentifier("story.cardData.save")
                }
            }
            .task(id: session.speakerID) { await load() }
        }
        .storyAutoSheetChrome()
    }

    @ViewBuilder private func field(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(name, selection: Binding(
                get: { choices[name] ?? .hidden },
                set: { choices[name] = $0 }
            )) {
                ForEach(Access.Mode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
            }
            if let text = preview[name] {
                DisclosureGroup("查看数据 · \(text.utf8.count) 字节") {
                    StorySelectablePassage(title: "扩展数据", text: text, monospaced: true)
                }
            } else {
                Text("暂无数据").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        ready = false
        access = nil
        preview = [:]
        added = []
        notice = nil
        guard let target = Access(session: session) else {
            notice = "请先在人物管理里选择一个讲者。"
            ready = true
            return
        }
        var data: [String: Data] = [:]
        if let id = target.sourceID {
            do { data = try await StoryCharacterCardArchive.shared.extensionFields(id: id) }
            catch is CancellationError { return }
            catch { notice = "未能读取原卡。可以核对已有的本局副本或撤销权限。" }
        }
        guard !Task.isCancelled else { return }
        let state = StoryTavernScriptState.load(target.sessionID)
        for key in Set(data.keys).union(target.modes.keys) {
            if let row = state[target.stateKey(key)] {
                data[key] = row["value"].flatMap { value in
                    try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys])
                }
            }
        }
        preview = data.mapValues { String(decoding: $0, as: UTF8.self) }
        access = target
        choices = target.modes
        sharesPortrait = target.sharesPortrait
        ready = true
    }

    private func save(_ modes: [String: Access.Mode], portrait: Bool) {
        guard !locked, let access, Access(session: session) == access else {
            notice = "讲者或权限已变化，请重新打开。"
            return
        }
        do {
            try access.replacing(modes, sharesPortrait: portrait)
            applied()
            dismiss()
        } catch {
            notice = "未能保存选择，请重新打开核对。"
        }
    }
}
