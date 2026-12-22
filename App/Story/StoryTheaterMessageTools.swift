import ReaderDomain
import SwiftUI

enum StoryCreativeSheet: String, Identifiable {
    case pluginCommands, cardData, hearing, cast, compare, timeline, compareBranches, reorder, readAloud, documents, group, connectBook
    var id: String { rawValue }
}

enum StoryCreativeAction {
    case export(StoryChatExportMode)
    case editor, templates, pluginCommands, cardData, hearing, cast, compare, timeline, compareBranches, rewrite, speak, reorder, readAloud, documents, group, connectBook
    case generate(StoryGenerationType), write(StoryMessageKind)
}

struct StoryCreativeMenu: View {
    let hasText: Bool
    let hasReply: Bool
    let hasChoices: Bool
    let hasParent: Bool
    let canReorder: Bool
    let canConnectBook: Bool
    let canArrange: Bool
    let canEditHearing: Bool
    let speaker: String
    let select: (StoryCreativeAction) -> Void
    @State private var confirmHearingExport = false

    var body: some View {
        Menu {
            Button { select(.editor) } label: { Label("展开本幕草稿", systemImage: "arrow.up.left.and.arrow.down.right") }
                .accessibilityIdentifier("story.action.editor")
            Button { select(.templates) } label: { Label("行动模板与收藏", systemImage: "text.badge.star") }
                .accessibilityIdentifier("story.action.templates")
            Button { select(.cast) } label: { Label("玩家与群聊角色", systemImage: "person.2") }
                .accessibilityIdentifier("story.action.cast")
            if canEditHearing {
                Button { select(.hearing) } label: { Label("谁听到了哪些话", systemImage: "ear") }
                    .accessibilityIdentifier("story.action.hearing")
            }
            if canArrange {
                Button { select(.group) } label: { Label("安排一轮对话", systemImage: "person.3.sequence") }
                    .accessibilityIdentifier("story.group.arrange")
            }
            Section("模型协作") {
                Button { select(.speak) } label: { Label("请角色主动发言", systemImage: "bubble.left") }
                Button { select(.generate(.continue)) } label: { Label("接着上一条写", systemImage: "text.append") }
                    .disabled(!hasReply)
                Button { select(.generate(.swipe)) } label: { Label("生成另一个候选", systemImage: "rectangle.stack") }
                    .disabled(!hasReply)
                Button { select(.rewrite) } label: { Label("用草稿改写行动并重演", systemImage: "pencil.line") }
                    .disabled(!hasReply || !hasText)
                Button { select(.generate(.impersonate)) } label: { Label("帮我拟一句", systemImage: "pencil.and.outline") }
                Button { select(.generate(.quiet)) } label: { Label("场外提问，不入剧情", systemImage: "questionmark.bubble") }
                    .disabled(!hasText)
            }
            Menu {
                Button("玩家发言") { select(.write(.user)) }
                Button("以「\(speaker)」发言") { select(.write(.assistant)) }
                Button("旁白") { select(.write(.narrator)) }
                Button("场外说明") { select(.write(.ooc)) }
                Button("本地注释，不发给模型") { select(.write(.system)) }
            } label: { Label("仅将输入记入本局", systemImage: "square.and.pencil") }
                .disabled(!hasText)
            Button { select(.pluginCommands) } label: { Label("插件命令", systemImage: "terminal") }
                .accessibilityIdentifier("story.action.pluginCommands")
            Button { select(.cardData) } label: { Label("角色卡插件数据", systemImage: "person.badge.key.fill") }
                .accessibilityIdentifier("story.action.cardData")
            Button { select(.documents) } label: { Label("资料库与引用", systemImage: "books.vertical") }
            Section("时间线") {
                if canConnectBook {
                    Button { select(.connectBook) } label: { Label("从小说接续这段聊天", systemImage: "book.closed") }
                        .accessibilityIdentifier("story.action.connectBook")
                }
                Button { select(.compare) } label: { Label("对照候选结果", systemImage: "rectangle.split.2x1") }
                    .disabled(!hasChoices)
                Button { select(.reorder) } label: { Label("整理消息与排除上下文", systemImage: "list.bullet.indent") }
                    .disabled(!canReorder)
                Button { select(.readAloud) } label: { Label("分角色连续朗读", systemImage: "speaker.wave.2") }
                Button { select(.timeline) } label: { Label("原著分歧与后续事件", systemImage: "signpost.right") }
                if hasParent {
                    Button { select(.compareBranches) } label: { Label("对照分支", systemImage: "arrow.triangle.branch") }
                }
                Menu {
                    Section("酒馆 JSONL，不携带知情规则") {
                        Button("仅当前可见对白") { select(.export(.visibleDialogue)) }
                        Button("完整记录，含隐藏消息、候选和变量") { select(.export(.complete)) }
                    }
                    Button("阅境 JSONL，含角色知情…") { confirmHearingExport = true }
                        .disabled(!canEditHearing)
                        .accessibilityIdentifier("story.export.hearing")
                } label: { Label("导出酒馆聊天", systemImage: "square.and.arrow.up") }
            }
        } label: {
            Image(systemName: "plus.circle")
                .font(.title3.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多创作方式")
        .accessibilityIdentifier("story.action.more")
        .confirmationDialog("导出含角色知情的阅境 JSONL？", isPresented: $confirmHearingExport, titleVisibility: .visible) {
            Button("导出含知情的文件") { select(.export(.withHearing)) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("文件以明文保存人物名单、原话、隐藏行、候选、改写行动、未听到的设置和转述。请只在可信设备间传递。此格式不迁移角色卡、变量或插件数据。")
        }
    }
}

struct StoryReplyChooser: View {
    let choices: [StoryReplyCandidate]
    let choose: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(choices) { choice in
                    Section {
                        if !choice.action.isEmpty {
                            StorySelectablePassage(title: "本版行动", text: choice.action).font(.subheadline).foregroundStyle(.secondary)
                        }
                        StorySelectablePassage(title: "候选回复", text: choice.narration)
                        if let location = choice.location, !location.isEmpty {
                            Label(location, systemImage: "mappin.and.ellipse").font(.footnote)
                        }
                        if !choice.items.isEmpty {
                            Label(choice.items.joined(separator: "、"), systemImage: "bag").font(.footnote)
                        }
                        ForEach(Array(choice.changes.enumerated()), id: \.offset) { _, change in
                            Label(change, systemImage: "point.3.connected.trianglepath.dotted").font(.footnote)
                        }
                        if choice.selected {
                            Label("当前版本", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                        } else {
                            Button("使用这个版本") { dismiss(); choose(choice.id) }
                        }
                    } header: {
                        Text(["候选 \(choice.id + 1)", choice.speaker, choice.model].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("对照候选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .storyAutoSheetChrome()
    }
}

struct StoryDraftProposal: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    var quickAction: StoryQuickAction?
}

struct StoryDraftProposalView: View {
    let proposal: StoryDraftProposal
    let existing: String
    let apply: (String, StoryQuickAction?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(proposal: StoryDraftProposal, existing: String, apply: @escaping (String, StoryQuickAction?) -> Void) {
        self.proposal = proposal
        self.existing = existing
        self.apply = apply
        _text = State(initialValue: proposal.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !proposal.text.isEmpty {
                    Section("可编辑内容") {
                        TextEditor(text: $text).frame(minHeight: 140)
                    }
                }
                if let action = proposal.quickAction, !action.variableUpdates.isEmpty {
                    Section("将修改的本局变量") {
                        ForEach(action.variableUpdates.keys.sorted(), id: \.self) { key in
                            LabeledContent(key, value: action.variableUpdates[key] ?? "")
                        }
                    }
                }
                if !existing.isEmpty, !text.isEmpty {
                    Section("原草稿") { Text(existing).foregroundStyle(.secondary) }
                }
                Section {
                    if !text.isEmpty {
                        Button(existing.isEmpty ? "放入草稿" : "替换草稿") { accept(text) }
                        if !existing.isEmpty {
                            Button("另起一行追加") { accept(existing + (existing.hasSuffix("\n") ? "" : "\n") + text) }
                        }
                    } else if proposal.quickAction?.variableUpdates.isEmpty == false {
                        Button("应用变量") { accept(existing) }
                    }
                } footer: {
                    Text("确认只会修改本地草稿和列出的变量。不会自动发送消息。")
                }
            }
            .storyAutoToolSurface()
            .navigationTitle(proposal.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .storyAutoSheetChrome()
    }
    private func accept(_ value: String) {
        dismiss()
        apply(value, proposal.quickAction)
    }
}
