import Foundation
import ReaderDomain
import SwiftUI

/// The original, reusable identities and observed branch references have separate lifetimes.
/// No branch, model request or book is opened when inspecting the card.
@MainActor
struct StoryCharacterCardPreview: View {
    let service: LibraryService?
    let cardID: String
    let currentPlayer: StoryPersona?
    let onAdd: ((StoryTavernCard) -> Void)?
    let onUse: ((StoryPersona) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var card: StoryTavernCard?
    @State private var identities: [StoryCardPersona] = []
    @State private var preferred: UUID?
    @State private var associations: [StoryCharacterCardConnection]?
    @State private var pendingRemoval: StoryCardPersona?
    @State private var loading = true
    @State private var loadingConnections = false
    @State private var saving = false
    @State private var templateError: String?
    @State private var connectionError = false
    @State private var operation: Task<Void, Never>?
    @State private var lookup: Task<Void, Never>?

    var body: some View {
        List {
            if loading {
                ProgressView("读取本机原卡…")
            } else if let card {
                summary(card)
                if onUse != nil { players(card) }
            } else {
                Text("卡库原件已移除或校验失败。本局已保存的人物设定仍可使用。")
            }
            if let service { relatedStories(service) }
        }
        .navigationTitle("角色卡预览")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if onAdd == nil {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .task(id: cardID) { await load() }
        .onDisappear { operation?.cancel(); lookup?.cancel() }
        .confirmationDialog("从这张卡移除身份？", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { identity in
            Button("移除「\(identity.name)」", role: .destructive) { changeTemplates(removing: identity.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("已经带入故事的身份和其他卡片上的身份不会改变。")
        }
    }

    private func summary(_ source: StoryTavernCard) -> some View {
        Section {
            HStack {
                StoryCardPortrait(id: cardID)
                VStack(alignment: .leading) {
                    Text(source.name.isEmpty ? "待命名角色" : source.name).font(.headline)
                    Text([source.creator, source.characterVersion].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !source.tags.isEmpty { Text(source.tags.joined(separator: " · ")).font(.caption) }
            if !source.description.isEmpty { StorySelectablePassage(title: "角色介绍", text: source.description) }
            if !source.personality.isEmpty || !source.scenario.isEmpty {
                DisclosureGroup("性格与场景") {
                    if !source.personality.isEmpty { StorySelectablePassage(title: "性格", text: source.personality) }
                    if !source.scenario.isEmpty { StorySelectablePassage(title: "场景", text: source.scenario) }
                }
            }
            let greetings = source.fields.greetings(group: true)
            if !greetings.isEmpty {
                DisclosureGroup("开场 · \(greetings.count)") {
                    ForEach(greetings) { choice in
                        VStack(alignment: .leading) {
                            Text(choice.title).font(.caption).foregroundStyle(.secondary)
                            StorySelectablePassage(title: choice.title, text: choice.text)
                        }
                    }
                }
            }
            Text("内置世界书 \(source.worldBookEntries.count) 条 · 正则 \(source.regexRules.count) 条 · 助手脚本 \(source.helperScripts.count) 条")
                .font(.footnote).foregroundStyle(.secondary)
            if source.rekeyedHelperCount > 0 {
                Text("有 \(source.rekeyedHelperCount) 条脚本缺少标识或标识重复，已在本机独立编号。请在人物设置中逐条核对，再决定允许加载哪些脚本。原卡保持不变。")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if let onAdd {
                Button("使用这张角色卡") { onAdd(source) }
                    .disabled(saving)
                    .accessibilityIdentifier("story.card.addPreviewed")
            }
        } header: {
            Text("卡库原件")
        } footer: {
            Text("预览使用原始资料。各局中的改名、设置和脚本授权单独保存在本局。")
        }
    }

    private func players(_ source: StoryTavernCard) -> some View {
        Section {
            if let player = currentPlayer {
                Button { changeTemplates() } label: {
                    Label("保存当前身份「\(player.name)」", systemImage: "person.crop.circle.badge.plus")
                }
                .disabled(player.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("story.card.keepPlayer")
            }
            if saving { ProgressView() }
            if let templateError { Text(templateError).foregroundStyle(.red) }
            if identities.isEmpty && !saving { Text("尚未为这张卡保存玩家身份。").foregroundStyle(.secondary) }
            ForEach(identities) { identity in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(identity.name).font(.headline)
                        Spacer()
                        Text(identity.savedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    if !identity.description.isEmpty { StorySelectablePassage(title: "身份描述", text: identity.description).font(.subheadline) }
                    Button { setDefault(preferred == identity.id ? nil : identity.id) } label: {
                        Label(preferred == identity.id ? "已绑定此卡，点此取消默认" : "设为这张卡的默认身份",
                              systemImage: preferred == identity.id ? "star.fill" : "star")
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("story.card.defaultPlayer")
                    HStack {
                        Button(onAdd == nil ? "在本局使用副本" : "带入此身份和角色卡") {
                            onUse?(identity.makePlayer())
                            if let onAdd { onAdd(source) } else { dismiss() }
                        }
                        .accessibilityIdentifier("story.card.usePlayer")
                        Spacer()
                        Button("移除", role: .destructive) { pendingRemoval = identity }
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("这张卡的玩家身份")
        } footer: {
            Text("保存和绑定立即在本机生效，取消开局也会保留。由这张卡开始新对话时优先填入绑定身份。手动指定和已有聊天不受影响。副本仅包含姓名和描述。")
        }
        .disabled(saving)
    }

    private func relatedStories(_ service: LibraryService) -> some View {
        Section {
            Button { loadConnections(service) } label: {
                Label(associations == nil ? "查看关联人物和章节" : "刷新关联", systemImage: "person.2")
            }
            .disabled(loadingConnections)
            .accessibilityIdentifier("story.card.connections")
            if loadingConnections { ProgressView() }
            if connectionError { Text("暂时无法读取本地存档，请重试。").foregroundStyle(.red) }
            if let associations {
                if associations.isEmpty { Text("当前没有使用这份原卡的已保存故事。").foregroundStyle(.secondary) }
                ForEach(associations) { item in
                    DisclosureGroup {
                        Text("本卡在此局的名字 · " + item.names.joined(separator: "、"))
                        if let number = item.chapterNumber, let title = item.chapterTitle {
                            Text("开局目录第 \(number) 项 · \(title)")
                            if let first = item.openingSpeaker {
                                Text(first ? "此卡为开局讲者" : "开局讲者为其他角色").font(.caption)
                            } else {
                                Text("未记录开局讲者标识").font(.caption)
                            }
                        } else {
                            Text(item.standalone ? "未绑定小说" : "未记录指定开局章节")
                        }
                        ForEach(item.chapters) { chapter in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: "\(chapter.actor) · \(chapter.title)")
                                Text("来源 · 玩家登记时的本局时间线标题").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if item.relationships.isEmpty {
                            Text("本局未登记与此卡有关的人物关系。").font(.footnote).foregroundStyle(.secondary)
                        } else {
                            ForEach(item.relationships) { link in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: "\(link.source) → \(link.player ? "玩家身份 · " : "")\(link.target)")
                                        .font(.subheadline.bold())
                                    Text(verbatim: link.note)
                                    Text("来源 · 人物表单手动登记").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if item.coStars.isEmpty {
                            Text("没有其他同局角色。").foregroundStyle(.secondary)
                        } else {
                            ForEach(item.coStars) { peer in
                                LabeledContent(peer.name, value: peer.present ? "在场" : "离场")
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                            Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                            if let fork = item.forkSequence {
                                Text(fork == 0 ? "从序幕分支" : "从第 \(fork) 回合分支").font(.caption)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("关联故事")
        } footer: {
            Text("按本机存档的原卡标识核对各分支。关系由玩家在人物表单登记。同局名单和开局目录不代表原著关系或原著出场章节。未保存的改动不会显示，这里也不会读取小说正文或聊天记录。")
        }
    }

    private func load() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        let loaded = try? await StoryCharacterCardArchive.shared.load(id: cardID)
        guard !Task.isCancelled else { return }
        card = loaded
        guard onUse != nil, loaded != nil else { return }
        do {
            let saved = try await StoryCharacterCardArchive.shared.playerTemplates(for: cardID)
            let selected = try await StoryCharacterCardArchive.shared.defaultPlayerID(for: cardID)
            guard !Task.isCancelled else { return }
            identities = saved
            preferred = selected
        } catch is CancellationError {
        } catch { templateError = "无法读取本卡保存的身份。" }
    }

    private func setDefault(_ id: UUID?) {
        guard !saving else { return }
        saving = true
        templateError = nil
        operation = Task { @MainActor in
            defer { saving = false; operation = nil }
            do {
                try await StoryCharacterCardArchive.shared.setDefaultPlayer(id, for: cardID)
                preferred = id
            } catch is CancellationError {
            } catch { templateError = "无法更新本卡的默认身份。" }
        }
    }

    private func changeTemplates(removing removedID: UUID? = nil) {
        guard !saving else { return }
        saving = true
        templateError = nil
        operation = Task { @MainActor in
            defer { saving = false; operation = nil }
            do {
                let rows: [StoryCardPersona]
                if let removedID {
                    rows = try await StoryCharacterCardArchive.shared.removePlayer(removedID, for: cardID)
                } else if let currentPlayer {
                    rows = try await StoryCharacterCardArchive.shared.keepPlayer(currentPlayer, for: cardID)
                } else { return }
                try Task.checkCancellation()
                identities = rows
                if removedID == preferred { preferred = nil }
            } catch is CancellationError {
            } catch { templateError = "身份变更未保存，请检查本机卡库后重试。" }
        }
    }

    private func loadConnections(_ service: LibraryService) {
        guard !loadingConnections else { return }
        loadingConnections = true
        connectionError = false
        associations = nil
        lookup = Task { @MainActor in
            defer { loadingConnections = false; lookup = nil }
            do {
                let saved = try await service.storyCardConnections(for: cardID)
                try Task.checkCancellation()
                associations = saved
            } catch is CancellationError {
            } catch { connectionError = true }
        }
    }
}
