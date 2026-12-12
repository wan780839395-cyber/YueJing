import ReaderDomain
import SwiftUI

@MainActor
struct StoryQuickReplySetsView: View {
    typealias List = StoryQuickReplySetConfiguration
    let appearance: LibraryAppearance
    let library: [StoryQuickAction]
    let sessionID: UUID?
    let store: LibraryStore?

    @State private var session: StorySession?
    @State private var bindings = StoryQuickReplySetStore.load(for: nil)
    @State private var proposed: List?
    @State private var scope: StoryQuickReplyScope = .global
    @State private var errorText: String?
    @State private var sharedSets = Set<String>()

    private var selected: List { bindings[scope] ?? (scope == .global ? .installed(in: library) : List()) }
    private var canBindSpeaker: Bool { session?.speakerID != nil || session?.speakerCard?.sourceID != nil }

    var body: some View {
        DisclosureGroup("快捷回复集合与顺序") {
            VStack(alignment: .leading, spacing: 12) {
                Text("按全局、本局、讲者的顺序找按钮。同一集合只执行一次。隐藏集合仍可响应已允许的事件。未选中的集合可由「集合名.按钮名」明确调用。")
                    .font(.caption).foregroundStyle(appearance.secondary)
                if session != nil {
                    Picker("使用范围", selection: $scope) {
                        Text("全局").tag(StoryQuickReplyScope.global)
                        Text("本局").tag(StoryQuickReplyScope.chat)
                        if canBindSpeaker { Text("讲者").tag(StoryQuickReplyScope.character) }
                    }.pickerStyle(.segmented)
                }
                if scope == .character, let session { speakerSelector(session) }
                if scope == .chat, let proposed { importedLinks(proposed) }
                if scope == .global {
                    Toggle("按导入顺序使用全部集合", isOn: Binding(
                        get: { bindings.global == nil },
                        set: { enabled in save(enabled ? nil : selected) }
                    ))
                    Text("指定全局顺序后，新导入的集合需在这里选用。想让一组按钮只在某个故事出现，先从全局移除，再加入本局。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
                let chosen = selected
                let names = List.installed(in: library).setList.map(\.set)
                let available = Set(names)
                let linked = Set(chosen.setList.map(\.set))
                ForEach(Array(chosen.setList.enumerated()), id: \.element.id) { index, link in
                    row(link, position: index, count: chosen.setList.count, installed: available.contains(link.set))
                }
                ForEach(names.filter { !linked.contains($0) }, id: \.self) { name in
                    Button { change { $0.set(name, active: true) } } label: {
                        Label("加入「\(title(name))」", systemImage: "plus.circle")
                    }
                }
                if let id = session?.id, !names.isEmpty {
                    DisclosureGroup("分享给本局网页插件") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("已启用的插件可读取并调用所选集合，包括隐藏按钮和命令原文。只共享当前讲者可用的集合，插件提出的发言仍需核对。修改集合内容或另开分支后请重新选择。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                            ForEach(names, id: \.self) { name in
                                Toggle(title(name), isOn: Binding(
                                    get: { sharedSets.contains(name) },
                                    set: { enabled in share(name, enabled: enabled, id: id) }
                                ))
                            }
                        }
                        .padding(.top, 8)
                    }
                }
                if names.isEmpty && chosen.setList.isEmpty {
                    Text("导入包含 qrList 的 JSON 文件后，可在这里挑选集合。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
                if let errorText { Text(errorText).foregroundStyle(appearance.sealAccent) }
            }
            .padding(.top, 12)
            .font(.subheadline)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14))
        .task(id: sessionID) { await load() }
        .onChange(of: library) { updated in
            if let sessionID { sharedSets = StoryQuickReplySharing.shared(updated, sessionID: sessionID) }
        }
        .accessibilityIdentifier("story.tavern.quickReplies.sets")
    }

    private func title(_ set: String) -> String { set.isEmpty ? "未命名集合" : set }

    @ViewBuilder
    private func speakerSelector(_ target: StorySession) -> some View {
        let members = target.profile?.cast?.presentMembers ?? []
        if members.count > 1 {
            Menu {
                ForEach(members) { member in
                    Button(member.card.name) {
                        guard let next = target.selectingGroupMember(member.id) else { return }
                        session = next
                        bindings = StoryQuickReplySetStore.load(for: next)
                    }
                }
            } label: {
                Label("设置讲者 · \(target.characterName)", systemImage: "person.2")
            }
        } else { Text("讲者 · " + target.characterName) }
        Text(target.speakerCard?.sourceID?.isEmpty == false
             ? "同一份原卡在其他聊天里也会采用这个设置。"
             : "按本局成员区分，另开分支时会复制当前选择。")
            .font(.caption).foregroundStyle(appearance.secondary)
    }

    private func importedLinks(_ proposed: List) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("聊天记录建议的集合").fontWeight(.medium)
            Text(proposed.setList.isEmpty ? "空列表" : proposed.setList.map {
                title($0.set) + ($0.isVisible ? "" : "（隐藏）")
            }.joined(separator: "、"))
            .font(.caption)
            Button("用这份名单替换本局选择") { save(proposed) }
            Text("只关联已经安装的集合，不改变脚本权限。全局和讲者选择保持独立。")
                .font(.caption).foregroundStyle(appearance.secondary)
        }
    }

    private func row(_ link: List.Link, position: Int, count: Int, installed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(position + 1) · " + title(link.set)).fontWeight(.medium)
                Spacer()
                Button { change { $0.move(link.set, by: -1) } } label: { Image(systemName: "arrow.up") }
                    .disabled(position == 0).accessibilityLabel("提前")
                Button { change { $0.move(link.set, by: 1) } } label: { Image(systemName: "arrow.down") }
                    .disabled(position + 1 == count).accessibilityLabel("延后")
                Button { change { $0.set(link.set, active: false) } } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel("从这个范围移除")
            }
            if !installed { Text("未安装此集合").foregroundStyle(appearance.sealAccent).font(.caption) }
            Toggle("在输入栏显示集合", isOn: Binding(get: { link.isVisible },
                set: { enabled in change { $0.show(link.set, visible: enabled) } })).font(.footnote)
            Divider()
        }
    }

    private func change(_ operation: (inout List) -> Void) {
        var next = selected
        operation(&next)
        save(next)
    }

    private func save(_ value: List?) {
        do {
            try StoryQuickReplySetStore.save(value, scope: scope, session: session)
            bindings = StoryQuickReplySetStore.load(for: session)
            errorText = nil
            StoryQuickActionSettings.notifyChange()
        } catch { errorText = "无法保存集合选择。请检查当前对话和讲者。" }
    }

    private func share(_ name: String, enabled: Bool, id: UUID) {
        guard sessionID == id else { return }
        do {
            let current = StoryQuickActionSettings.loadAll()
            try StoryQuickReplySharing.set(name, enabled: enabled, sessionID: id, reviewed: library, current: current)
            sharedSets = StoryQuickReplySharing.shared(current, sessionID: id)
            StoryPersistentWebHostPool.shared.release(sessionID: id)
            StoryQuickActionSettings.notifyChange()
            errorText = nil
        } catch { errorText = "按钮内容有变化，请重新打开工坊后核对。" }
    }

    private func load() async {
        session = nil
        proposed = nil
        scope = .global
        bindings = StoryQuickReplySetStore.load(for: nil)
        guard let sessionID, let store else { return }
        do {
            guard let loaded = try await store.storySessions().first(where: { $0.id == sessionID }) else {
                throw StoryTurnError.unavailableSession
            }
            let metadata = try await store.storyTavernMetadata(sessionID: sessionID)
            try Task.checkCancellation()
            session = loaded
            sharedSets = StoryQuickReplySharing.shared(library, sessionID: sessionID)
            bindings = StoryQuickReplySetStore.load(for: loaded)
            proposed = metadata.proposedQuickReplySets
        } catch {
            if !Task.isCancelled { errorText = "无法载入当前聊天的集合设置。" }
        }
    }
}
