import ReaderDomain
import SwiftUI

/// A round is local to this presentation. There is no timer, persisted auto-send
/// switch, or hidden continuation after the reader leaves the branch.
@MainActor
struct StoryGroupRoundSheet: View {
    let session: StorySession
    let turns: [StoryTurn]
    let draft: String
    let directModel: StoryModelConfiguration?
    let onStart: (StoryGroupRound) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var members: [StoryCastMember]
    @State private var selected: Set<UUID>
    @State private var useDraft: Bool
    @State private var automatic = false
    @State private var confirming = false
    @State private var failed = false

    init(session: StorySession, turns: [StoryTurn], draft: String, directModel: StoryModelConfiguration?,
         onStart: @escaping (StoryGroupRound) -> Void) {
        self.session = session
        self.turns = turns
        self.draft = draft
        self.directModel = directModel
        self.onStart = onStart
        let roster = session.profile?.cast?.presentMembers ?? []
        _members = State(initialValue: roster)
        _selected = State(initialValue: Set(roster.map(\.id)))
        _useDraft = State(initialValue: !draft.isEmpty)
    }

    private var order: [UUID] { members.filter { selected.contains($0.id) }.map(\.id) }
    private var allowsDirect: Bool {
        directModel?.directStorySend == true &&
        !members.contains { selected.contains($0.id) && $0.modelProfileID != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                if !draft.isEmpty {
                    Section {
                        Toggle("先发出我的行动", isOn: $useDraft)
                        Text(verbatim: draft).font(.callout).foregroundStyle(.secondary)
                    } footer: {
                        Text("勾选后只在第一条请求中发出。关闭会保留草稿，让人物从当前场景开始。")
                    }
                }
                Section {
                    ForEach(members) { member in
                        HStack(spacing: 12) {
                            Button { toggle(member.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected.contains(member.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading) {
                                        Text(verbatim: member.card.promptName)
                                        Text(member.modelProfileID == nil ? "跟随主模型" : "使用角色绑定模型")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { move(member.id, -1) } label: { Image(systemName: "arrow.up").frame(width: 32, height: 38) }
                                .accessibilityLabel("向前移动").disabled(members.first?.id == member.id)
                            Button { move(member.id, 1) } label: { Image(systemName: "arrow.down").frame(width: 32, height: 38) }
                                .accessibilityLabel("向后移动").disabled(members.last?.id == member.id)
                        }
                    }.buttonStyle(.borderless)
                } header: { Text("本轮发言顺序 · \(order.count) 人") }
                footer: {
                    Text("每人发言一次，后发言的人能看到已入库的回复。顺序只用于这一轮，不会更改人物表。")
                }
                Section {
                    if allowsDirect {
                        Toggle("本轮连续直发", isOn: $automatic)
                    }
                    Button(allowsDirect && automatic ? "核对连续发送" : "预览第一条") {
                        if allowsDirect && automatic { confirming = true } else { begin(false) }
                    }
                    .disabled(order.isEmpty)
                    if failed { Text("名单已变动，请返回剧场重选。") }
                } footer: {
                    Text(allowsDirect && automatic
                        ? "直发仅限这份名单。超出上下文估算、发生错误或切换界面时暂停。可随时结束排队。"
                        : "每人发言前分别预览和确认。角色使用独立模型时始终逐条确认。")
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("安排一轮对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .confirmationDialog("用「\(directModel?.model ?? "")」连续生成 \(order.count) 条回复？",
                                isPresented: $confirming, titleVisibility: .visible) {
                Button("按当前顺序开始") { begin(true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("每条都会向已配置的主模型发送本局上下文，按当前授权执行工具和已开启的任务，可能产生额外费用。")
            }
        }
        .storyAutoSheetChrome()
    }

    private func move(_ id: UUID, _ offset: Int) {
        guard let i = members.firstIndex(where: { $0.id == id }), members.indices.contains(i + offset) else { return }
        members.swapAt(i, i + offset)
    }

    private func toggle(_ id: UUID) {
        if !selected.insert(id).inserted { selected.remove(id) }
        if !allowsDirect { automatic = false }
    }

    private func begin(_ direct: Bool) {
        do {
            let round = try StoryGroupRound(session: session, turns: turns, order: order,
                                            firstAction: useDraft ? draft : nil, automatic: direct && allowsDirect)
            onStart(round)
            dismiss()
        } catch { failed = true }
    }
}
