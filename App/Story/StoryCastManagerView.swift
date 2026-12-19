import Foundation
import ImageIO
import ReaderDomain
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct StoryCastManagerView: View {
    let service: LibraryService
    let session: StorySession
    let onSave: (StorySession) -> Void
    @State private var cast: StoryCast
    @State private var saving: Task<Void, Never>?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(service: LibraryService, session: StorySession, onSave: @escaping (StorySession) -> Void) {
        self.service = service
        self.session = session
        self.onSave = onSave
        _cast = State(initialValue: StoryCast(session: session))
    }

    var body: some View {
        NavigationStack {
            StoryCastForm { appearance in
                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .foregroundStyle(appearance.sealAccent)
                        .listRowBackground(appearance.surface)
                }
                StoryCastEditor(service: service, appearance: appearance, cast: $cast, creating: false,
                                hasBuild: session.profile?.formattedAnchorText.isEmpty == false,
                                sessionID: session.id)
            }
            .disabled(saving != nil)
            .navigationTitle("玩家与群聊角色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving == nil ? "保存" : "保存中…") { save() }
                        .disabled(saving != nil || !cast.isValid)
                        .accessibilityIdentifier("story.cast.save")
                }
            }
        }
        .storyAutoSheetChrome()
        .interactiveDismissDisabled(saving != nil)
        .onDisappear { saving?.cancel() }
    }

    private func save() {
        guard saving == nil else { return }
        issue = nil
        saving = Task { @MainActor in
            defer { saving = nil }
            do {
                let updated = try await service.updateStoryCast(cast, expected: session)
                try Task.checkCancellation()
                StoryHaptics.commitSuccess()
                onSave(updated)
                dismiss()
            } catch is CancellationError {
            } catch StoryTurnError.staleCount {
                issue = "这段故事的人物资料已变化。请关闭后重新打开，核对最新资料再保存。"
            } catch StoryGenerationError.busy {
                issue = "本局正在生成，完成后再保存。"
            } catch {
                issue = "人物资料未保存，请稍后重试。"
            }
        }
    }
}

@MainActor
struct StoryCastEditor: View {
    let service: LibraryService
    let appearance: LibraryAppearance
    @Binding var cast: StoryCast
    let creating: Bool
    let hasBuild: Bool
    var sessionID: UUID? = nil
    var playerSource: String? = nil
    var onDefaultsChanged: (() -> Void)? = nil
    @State private var showLibrary = false
    @State private var showPersonas = false
    @State private var status: String?
    @State private var modelProfiles: [StoryModelProfile] = []
    @State private var profileLoadFailed = false
    @State private var preview: StoryCastMember?
    @State private var pendingArchive: StoryCastMember?
    @State private var archiveTask: Task<Void, Never>?
    @State private var archiveMessage: String?
    @State private var matchingPlayer: Task<Void, Never>?

    var body: some View {
        rosterSection
        interactionSection
        charactersSection
        playerSection
        if !cast.isValid {
            Section { Text("请填写每个玩家身份和角色的名字，并确认当前讲者在场。").foregroundStyle(.red) }
                .listRowBackground(appearance.surface)
        }
    }

    private var rosterSection: some View {
        Section {
            Picker(selection: $cast.personaID) {
                ForEach(Array(cast.personas.enumerated()), id: \.element.id) { offset, who in
                    Text(choice(who.name, at: offset, count: cast.personas.count)).tag(who.id)
                }
            } label: {
                rosterLabel("当前身份", icon: "person.crop.circle", detail: playerSource, selected: true)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("story.cast.persona")
            let available = cast.presentMembers
            if available.isEmpty {
                rosterLabel("执笔者回应", icon: "pencil.tip", detail: "当前没有在场角色", selected: false)
            } else {
                Picker(selection: $cast.speakerID) {
                    ForEach(Array(available.enumerated()), id: \.element.id) { offset, member in
                        Text(choice(member.card.name, at: offset, count: available.count)).tag(Optional(member.id))
                    }
                } label: {
                    rosterLabel(cast.speakerMode == .manual ? "当前讲者" : "起始讲者", icon: "bubble.left.and.bubble.right",
                                detail: "\(available.count) 位在场", selected: false)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("story.cast.speaker")
            }
        } header: {
            Text(creating ? "本局人物" : "后续发言")
        } footer: {
            if !creating {
                Text("保存后生效。已保存的开场、消息和条目保持原样。")
            }
        }
        .listRowBackground(appearance.surface)
    }

    private func rosterLabel(_ title: String, icon: String, detail: String?, selected: Bool) -> some View {
        HStack(spacing: 10) {
            YueSeal(systemImage: icon, appearance: appearance, selected: selected)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(LibraryAppearance.bookTitleFont).foregroundStyle(appearance.foreground)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(minHeight: 48)
    }

    private var interactionSection: some View {
        Section {
            Picker("互动方式", selection: $cast.mode) {
                ForEach(StoryInteractionMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("story.cast.mode")
            ZStack(alignment: .leading) {
                Text(cast.mode.guidance)
                    .font(.footnote).foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .yueRevealTransition().id(cast.mode)
            }
            .yueMotion(value: cast.mode)
            Toggle("纯酒馆模式", isOn: $cast.isPureTavern)
                .accessibilityIdentifier("story.cast.pure")
        } header: {
            Text("互动方式")
        } footer: {
            Text(cast.isPureTavern ? "保留角色、预设和聊天上下文。关闭后可使用阅境的剧情增强。" : "阅境增强已开启。可结合原著背景和本局剧情继续故事。")
        }
        .listRowBackground(appearance.surface)
    }

    private var playerSection: some View {
        Section {
            ForEach($cast.personas) { $who in
                if who.id == cast.personaID {
                    TextField("你的名字", text: $who.name)
                        .accessibilityIdentifier("story.cast.playerName")
                    TextField("身份、经历、说话习惯（可留空）", text: $who.description, axis: .vertical)
                        .accessibilityIdentifier("story.cast.playerDescription")
                    if hasBuild { Toggle("带入本局人物档案", isOn: $who.usesCharacterProfile) }
                    StoryFittingRow(stackedSpacing: 4) {
                        Button("新增身份") {
                            let player = StoryPersona(name: "玩家 \(cast.personas.count + 1)")
                            cast.personas.append(player)
                            cast.personaID = player.id
                            status = nil
                        }
                        Button("存为模板") { saveTemplate(who) }
                            .disabled(who.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if cast.personas.count > 1 {
                            Button("移除", role: .destructive) { cast.removePersona(id: who.id) }
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button { showPersonas = true } label: { Label("载入玩家模板", systemImage: "person.crop.rectangle.stack") }
            Button { loadSuggestedPlayer() } label: {
                Label(matchingPlayer == nil ? "载入讲者绑定或全局默认身份" : "正在查找身份…", systemImage: "person.crop.circle.badge.checkmark")
            }
            .disabled(matchingPlayer != nil)
            .accessibilityIdentifier("story.cast.loadDefault")
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("玩家资料 · Persona")
        } footer: {
            Text("{{user}} 使用你的名字，{{persona}} 只带入当前身份。新对话优先采用起始讲者绑定的身份，其次是全局默认。手动编辑后按本局选择保存，切换讲者不会改变已保存的身份。")
        }
        .listRowBackground(appearance.surface)
        .sheet(isPresented: $showPersonas, onDismiss: onDefaultsChanged) {
            StoryPersonaSelector { who in
                cast.reusePlayer(who)
                status = nil
            }
        }
        .onDisappear { matchingPlayer?.cancel() }
    }

    private func choice(_ name: String, at offset: Int, count: Int) -> String {
        let label = name.isEmpty ? "待命名" : name
        return count > 1 ? "\(offset + 1) · \(label)" : label
    }

    private func loadSuggestedPlayer() {
        guard matchingPlayer == nil else { return }
        let id = cast.speaker?.card.sourceID
        let selected = cast.activePersona
        matchingPlayer = Task { @MainActor in
            defer { matchingPlayer = nil }
            do {
                let suggestion = try await StoryCharacterCardArchive.shared.suggestedPlayer(for: id)
                guard !Task.isCancelled, id == cast.speaker?.card.sourceID, selected == cast.activePersona else { return }
                guard let suggestion else {
                    status = "尚未设置默认身份。可在本机角色卡预览或玩家模板中设置。"
                    return
                }
                cast.reusePlayer(suggestion.copy())
                status = suggestion.cardID == nil ? "已载入全局默认身份的副本。" : "已载入当前讲者绑定身份的副本。"
            } catch is CancellationError {
            } catch { status = "读取默认身份失败，已保留当前身份。" }
        }
    }

    private func saveTemplate(_ persona: StoryPersona) {
        Task { @MainActor in
            do {
                try await StoryCharacterCardArchive.shared.savePersona(persona)
                status = "已将「\(persona.name)」的名字与描述存为本地模板。"
            } catch { status = "模板未保存，请稍后重试。" }
        }
    }

    private var charactersSection: some View {
        Section {
            if cast.presentMembers.count > 1 {
                Picker("发言方式", selection: $cast.speakerMode) {
                    ForEach(StoryGroupSpeakerMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story.cast.speakerMode")
                Text(cast.speakerMode.description)
                    .font(.footnote).foregroundStyle(.secondary)
                if cast.speakerMode != .manual {
                    Text("每次发送只选一位讲者。重摇或续写沿用原讲者。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if profileLoadFailed {
                Text("模型档案暂不可读，已保留原有绑定。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach($cast.members) { $member in
                StoryCastMemberFields(
                    member: $member, appearance: appearance, creating: creating, speaking: cast.speakerID == member.id,
                    modelProfiles: modelProfiles,
                    onPresent: { cast.setPresent($0, id: member.id) },
                    onSpeak: {
                        cast.setPresent(true, id: member.id)
                        cast.speakerID = member.id
                        cast.speakerMode = .manual
                    },
                    onRemove: { cast.removeMember(id: member.id) },
                    onInspect: {
                        if member.card.sourceID == nil { pendingArchive = member }
                        else { preview = member }
                    }
                )
            }
            .onMove { from, to in cast.members.move(fromOffsets: from, toOffset: to) }
            if cast.members.count > 1 { EditButton() }
            if !cast.members.isEmpty {
                NavigationLink {
                    StoryCastRelationshipEditor(cast: $cast, sessionID: sessionID)
                } label: {
                    LabeledContent(creating ? "本局人物关系" : "人物关系与章节",
                                   value: "\((cast.relationships?.count ?? 0) + (cast.chapterBindings?.count ?? 0)) 条")
                }
                .accessibilityIdentifier("story.cast.relationships")
            }
            if archiveTask != nil { ProgressView("正在存入本机卡库…") }
            if let archiveMessage { Text(archiveMessage).font(.footnote).foregroundStyle(.secondary) }
            Button { showLibrary = true } label: {
                Label("导入角色卡或从卡库添加", systemImage: "person.text.rectangle")
            }
            .accessibilityIdentifier("story.cast.library")
            Button {
                cast.add(StoryCastMember(name: "角色 \(cast.members.count + 1)"))
            } label: { Label("手动添加角色", systemImage: "person.badge.plus") }
            .accessibilityIdentifier("story.cast.addMember")
        } header: {
            Text("角色与群聊")
        } footer: {
            Text(creating
                 ? "讲者对应 {{char}}。只有勾选的在场角色会将内置世界书带入新局，各条目默认只在对应角色发言时参与。"
                 : "切换讲者后，下一条回复使用新讲者的卡片和对应条目。移出场不会删除条目。新加入的卡片需单独勾选才会载入内置世界书。")
        }
        .listRowBackground(appearance.surface)
        .sheet(isPresented: $showLibrary, onDismiss: onDefaultsChanged) {
            StoryCardLibraryView(service: service, currentPlayer: cast.activePersona,
                                 onUse: { cast.reusePlayer($0) }) { card in
                cast.add(StoryCastMember(card: card.fields))
            }
        }
        .sheet(item: $preview, onDismiss: onDefaultsChanged) { member in
            if let id = member.card.sourceID {
                NavigationStack {
                    StoryCharacterCardPreview(service: service, cardID: id, currentPlayer: cast.activePersona,
                                              onAdd: nil, onUse: { cast.reusePlayer($0) })
                }
            }
        }
        .confirmationDialog("将基本设定存为本机角色卡？", isPresented: Binding(
            get: { pendingArchive != nil }, set: { if !$0 { pendingArchive = nil } }
        ), presenting: pendingArchive) { member in
            Button("存为新的 JSON 卡") { archive(member) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("保存姓名、描述、性格、场景、开场、示例和提示词。玩家、模型、私有知识、脚本与世界书不写入。原件立即保存在卡库，本局关联在表单提交后生效。")
        }
        .onDisappear { archiveTask?.cancel() }
        .task(id: cast.members.isEmpty) {
            guard !cast.members.isEmpty else { return }
            let metadata = await Task.detached(priority: .userInitiated) {
                try? StoryModelVault.listProfiles().filter { $0.role != .image }
            }.value
            guard !Task.isCancelled else { return }
            profileLoadFailed = metadata == nil
            modelProfiles = metadata ?? []
        }
    }

    private func archive(_ member: StoryCastMember) {
        guard archiveTask == nil, member.card.sourceID == nil else { return }
        archiveMessage = nil
        archiveTask = Task { @MainActor in
            defer { archiveTask = nil }
            do {
                let card = try await StoryCharacterCardArchive.shared.saveCharacter(member.card)
                try Task.checkCancellation()
                if let index = cast.members.firstIndex(where: { $0.id == member.id }),
                   cast.members[index].card.sourceID == nil {
                    cast.members[index].card.sourceID = card.sourceID
                    cast.members[index].card.sourceCharacterName = card.name
                    preview = cast.members[index]
                }
                archiveMessage = "「\(card.name)」已存入卡库。下次可以在其他故事中选用这张卡。"
            } catch is CancellationError {
            } catch { archiveMessage = "未能保存角色卡。请核对角色名和本机存储空间。" }
        }
    }
}

@MainActor
private struct StoryCastMemberFields: View {
    @Binding var member: StoryCastMember
    let appearance: LibraryAppearance
    let creating: Bool
    let speaking: Bool
    let modelProfiles: [StoryModelProfile]
    let onPresent: (Bool) -> Void
    let onSpeak: () -> Void
    let onRemove: () -> Void
    let onInspect: () -> Void
    @State private var showExport = false

    var body: some View {
        DisclosureGroup {
            Toggle("在场", isOn: Binding(get: { member.isPresent }, set: { value in onPresent(value) }))
            if !speaking {
                Button("让此角色发言", action: onSpeak).buttonStyle(.borderless)
            }
            identity
            cardActions
            greetings
            if creating {
                if member.card.hasEmbeddedBook {
                    Toggle("将内置世界书带入新局", isOn: $member.includeWorldBook)
                        .disabled(!member.isPresent)
                }
            } else if member.card.hasEmbeddedBook {
                Toggle("保存时将内置世界书带入本局", isOn: Binding(
                    get: { member.importBookOnJoin == true },
                    set: { member.importBookOnJoin = $0 ? true : nil }
                ))
                .disabled(!member.isPresent)
                .accessibilityIdentifier("story.cast.importBookOnJoin")
            }
            routing
            StorySpeakerVoicePicker(selection: $member.speechVoiceID)
            details
            Button("移除角色", role: .destructive, action: onRemove).buttonStyle(.borderless)
        } label: {
            HStack(spacing: 12) {
                if let source = member.card.sourceID {
                    StoryCardPortrait(id: source)
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(speaking ? appearance.accent : appearance.edge, lineWidth: speaking ? 2 : 0.5)
                        }
                } else {
                    YueSeal(systemImage: "person.fill", appearance: appearance, selected: speaking, size: 44)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayName)
                        .font(LibraryAppearance.bookTitleFont)
                        .foregroundStyle(member.isPresent ? appearance.foreground : appearance.secondary)
                    Label(memberDetail, systemImage: speaking ? "bubble.left.fill" : member.isPresent ? "checkmark.circle" : "moon")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(speaking ? appearance.accent : appearance.secondary)
                }
            }
            .frame(minHeight: 52)
            .yueMotion(value: speaking)
            .yueMotion(value: member.isPresent)
        }
        .sheet(isPresented: $showExport) {
            StoryCharacterCardExportView(card: member.card)
        }
    }

    @ViewBuilder
    private var cardActions: some View {
        let unnamed = member.card.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button(action: onInspect) {
            Label(member.card.sourceID == nil ? "将基本设定存为角色卡" : "预览原卡、专属身份与关联",
                  systemImage: member.card.sourceID == nil ? "square.and.arrow.down" : "person.2")
        }
        .disabled(member.card.sourceID == nil && unnamed)
        .buttonStyle(.borderless)
        .accessibilityIdentifier("story.cast.preview")
        Button { showExport = true } label: {
            Label("导出当前角色卡 JSON", systemImage: "square.and.arrow.up")
        }
        .disabled(unnamed)
        .buttonStyle(.borderless)
        .accessibilityIdentifier("story.cast.exportEdited")
    }

    @ViewBuilder
    private var greetings: some View {
        TextField("首条消息", text: $member.card.firstMessage, axis: .vertical)
        DisclosureGroup("备选开场与群聊问候") {
            StoryCardGreetingList(title: "备选开场", values: $member.card.alternateGreetings)
            StoryCardGreetingList(title: "群聊开场", values: Binding(
                get: { member.card.groupOnlyGreetings ?? [] },
                set: { member.card.groupOnlyGreetings = $0.isEmpty ? nil : $0 }
            ))
            Text(creating ? "群聊开场只在多人在场时供选择。修改后请核对下方的开场选择。" :
                 "这里编辑的是角色卡的开场。已保存的开场和对话保持原样。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var identity: some View {
        TextField("角色名", text: $member.card.name)
        TextField("昵称（优先用于 {{char}}）", text: optionalText($member.card.nickname))
        TextField("角色描述", text: $member.card.description, axis: .vertical)
        TextField("性格", text: $member.card.personality, axis: .vertical)
        TextField("场景", text: $member.card.scenario, axis: .vertical)
    }

    private func optionalText(_ field: Binding<String?>) -> Binding<String> {
        Binding(get: { field.wrappedValue ?? "" }, set: { field.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private var displayName: String {
        let name = member.card.name
        let alias = member.card.promptName
        if name.isEmpty { return "待命名" }
        return alias == name ? name : "\(name) · \(alias)"
    }

    private var memberDetail: String {
        let state = speaking ? "讲者" : member.isPresent ? "在场" : "离场"
        guard let id = member.modelProfileID else { return state }
        let name = modelProfiles.first(where: { $0.id == id })?.name
        return state + " · " + (name ?? "已绑定模型")
    }

    @ViewBuilder
    private var routing: some View {
        Picker("发言模型", selection: $member.modelProfileID) {
            Text("跟随对话默认设置").tag(UUID?.none)
            if let selected = member.modelProfileID, !modelProfiles.contains(where: { $0.id == selected }) {
                Text("原档案不可用").tag(Optional(selected))
            }
            ForEach(modelProfiles) { model in
                Text("\(model.name) · \((model.protocolKind ?? .chat).title) · \(model.model)").tag(Optional(model.id))
            }
        }
        .accessibilityIdentifier("story.cast.profileBinding")
        if let selected = member.modelProfileID, let model = modelProfiles.first(where: { $0.id == selected }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: StoryModelVault.displayEndpoint(model.endpoint))
                    .font(.caption.monospaced()).textSelection(.enabled)
                Text("该角色发言时使用这份档案。更新档案会改变后续发送目标，发送前请核对地址和模型。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        DisclosureGroup("讲者私有知识 · \(member.privateKnowledge.count)") {
            Text("仅在这位角色发言时附入请求。模型可能在回复里透露这些资料，回复会进入共同聊天记录。")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach($member.privateKnowledge) { $entry in
                VStack(alignment: .leading) {
                    TextField("这位角色知道的事", text: $entry.text, axis: .vertical)
                    HStack {
                        Toggle("启用", isOn: $entry.enabled)
                        Button("删除", role: .destructive) {
                            let id = entry.id
                            member.privateKnowledge.removeAll { $0.id == id }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            Button("添加一条知识") { member.privateKnowledge.append(.init()) }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("story.cast.addKnowledge")
        }
    }

    @ViewBuilder
    private var details: some View {
        DisclosureGroup("作者署名与版本") {
            TextField("作者", text: optionalText($member.card.creator))
            TextField("角色版本", text: optionalText($member.card.characterVersion))
            TextField("作者说明", text: optionalText($member.card.creatorNotes), axis: .vertical)
            if let translated = member.card.translatedNotes, !translated.isEmpty {
                Text("原卡多语言说明随原卡扩展保留。").font(.footnote).foregroundStyle(.secondary)
                ForEach(translated.keys.sorted(), id: \.self) { language in
                    DisclosureGroup(Locale.current.localizedString(forIdentifier: language) ?? language) {
                        Text(translated[language] ?? "").font(.footnote).textSelection(.enabled)
                    }
                }
            }
        }
        DisclosureGroup("示例与提示词") {
            TextField("示例对白", text: $member.card.mesExample, axis: .vertical)
            TextField("系统提示词", text: $member.card.systemPrompt, axis: .vertical)
            TextField("历史后置提示词", text: $member.card.postHistoryInstructions, axis: .vertical)
            if let depth = member.card.depthPrompt {
                Text("深度 \(depth.depth) · \(depth.role)").font(.caption)
                StorySelectablePassage(title: "深度提示词", text: depth.prompt).font(.footnote)
            }
            if !member.card.regexRules.isEmpty {
                DisclosureGroup("角色卡正则 · \(member.card.regexRules.filter(\.enabled).count) / \(member.card.regexRules.count) 启用") {
                    ForEach(Array(member.card.regexRules.enumerated()), id: \.offset) { index, rule in
                        Toggle(rule.name, isOn: Binding(
                            get: { rule.enabled },
                            set: { member.card.setRegexEnabled($0, at: index) }
                        ))
                        Text(rule.pattern + " → " + rule.replacement)
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
        if let scripts = member.card.helperScripts, !scripts.isEmpty {
            DisclosureGroup("卡内脚本 · \(scripts.count)") {
                ForEach(Array(scripts.enumerated()), id: \.offset) { index, script in
                    DisclosureGroup("\(index + 1) · " + script.name + (script.enabled ? "" : "（卡内已关闭）")) {
                        Text(verbatim: "本局标识 · " + script.id)
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        if script.enabled {
                            Toggle("允许本条随卡加载", isOn: Binding(
                                get: { member.card.mutedScriptIDs?.contains(script.id) != true },
                                set: { member.card.setScriptIncluded($0, id: script.id) }
                            ))
                        }
                        StorySelectablePassage(title: "脚本原文", text: script.content, monospaced: true)
                    }
                }
                Text("开启后，卡内启用的脚本可由宿主读取对话和操作本局数据。只允许你信任的脚本。同名脚本各自加载，请核对是否重复。实际运行情况请查看运行记录。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("允许宿主加载本卡脚本", isOn: Binding(
                    get: { member.card.helperScriptsAllowed == true },
                    set: { member.card.helperScriptsAllowed = $0 }
                ))
                .accessibilityIdentifier("story.cast.allowCardScripts")
            }
        }
    }
}

@MainActor
private struct StoryCardGreetingList: View {
    let title: String
    @Binding var values: [String]

    var body: some View {
        ForEach(Array(values.indices), id: \.self) { index in
            HStack(alignment: .top) {
                TextField("\(title) \(index + 1)", text: Binding(
                    get: { values.indices.contains(index) ? values[index] : "" },
                    set: { if values.indices.contains(index) { values[index] = $0 } }
                ), axis: .vertical)
                Button(role: .destructive) {
                    if values.indices.contains(index) { values.remove(at: index) }
                } label: {
                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除\(title) \(index + 1)")
            }
        }
        Button("添加\(title)") { values.append("") }.buttonStyle(.borderless)
    }
}

extension StoryCharacterCardArchive {
    /// Downsample before transferring to the main actor. No original artwork enters a profile.
    func portrait(id: String, pixels: Int) throws -> Data? {
        guard let icon = try localIcon(id: id) else { return nil }
        try Task.checkCancellation()
        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let source = CGImageSourceCreateWithData(icon as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}

@MainActor
struct StoryCardPortrait: View {
    let id: String
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    private let side: CGFloat = 44

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.square").foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
        .task(id: id) {
            image = nil
            let data = try? await StoryCharacterCardArchive.shared.portrait(id: id, pixels: Int(ceil(side * scale)))
            guard !Task.isCancelled, let data else { return }
            image = UIImage(data: data)
        }
    }
}

@MainActor
private struct StoryPersonaSelector: View {
    let onSelect: (StoryPersona) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var personas: [StoryPersona] = []
    @State private var issue: String?
    @State private var preferred: UUID?
    @State private var busy = false
    @State private var query = ""

    private var matches: [StoryPersona] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty ? personas : personas.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            StoryCastForm { appearance in
                if let issue { Text(issue).foregroundStyle(.red) }
                Text("选中模板会给本局增加副本。设为全局默认后，将在新自由对话没有讲者绑定时自动填入。")
                    .font(.footnote).foregroundStyle(appearance.secondary)
                    .listRowBackground(Color.clear)
                if personas.isEmpty {
                    Text("还没有模板。在玩家资料下选择「存为模板」后可在此复用。")
                } else if matches.isEmpty {
                    Text("没有匹配的身份。").foregroundStyle(.secondary)
                }
                ForEach(matches) { who in
                    VStack(alignment: .leading, spacing: 4) {
                        Button { onSelect(who); dismiss() } label: {
                            HStack(alignment: .top, spacing: 12) {
                                YueSeal(systemImage: "person.fill", appearance: appearance, selected: preferred == who.id)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(who.name).font(LibraryAppearance.bookTitleFont).foregroundStyle(appearance.foreground)
                                    if !who.description.isEmpty {
                                        Text(who.description).font(.footnote).foregroundStyle(appearance.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "plus.circle").foregroundStyle(appearance.accent).accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(YuePressStyle())
                        .accessibilityHint("将这份身份的副本用于本局")
                        Button { update(who, deleting: false) } label: {
                            Label(preferred == who.id ? "取消全局默认" : "设为全局默认",
                                  systemImage: preferred == who.id ? "star.fill" : "star")
                                .frame(minHeight: 44)
                        }
                        .font(.footnote)
                        .accessibilityIdentifier("story.cast.globalDefault")
                    }
                    .buttonStyle(.borderless)
                    .listRowBackground(appearance.surface)
                    .swipeActions {
                        Button("删除", role: .destructive) { update(who, deleting: true) }
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("玩家模板")
            .searchable(text: $query, prompt: "查找身份名")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
            .task {
                do {
                    personas = try await StoryCharacterCardArchive.shared.personas()
                    preferred = try await StoryCharacterCardArchive.shared.defaultPlayerID()
                } catch { issue = "无法读取本地模板。" }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func update(_ player: StoryPersona, deleting: Bool) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let archive = StoryCharacterCardArchive.shared
                if deleting {
                    try await archive.deletePersona(id: player.id)
                    personas.removeAll { $0.id == player.id }
                } else {
                    try await archive.setDefaultPlayer(preferred == player.id ? nil : player.id)
                }
                preferred = try await archive.defaultPlayerID()
            } catch { issue = "玩家模板更新失败。" }
        }
    }
}

struct StoryCardExport: FileDocument {
    static var readableContentTypes: [UTType] { [.data, .json, .png] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct StoryCardLibraryView: View {
    let service: LibraryService?
    let currentPlayer: StoryPersona?
    let onUse: ((StoryPersona) -> Void)?
    let onSelect: (StoryTavernCard) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var handoff = StoryDocumentPickerHandoff()
    @State private var summaries: [StoryCharacterCardArchive.Summary] = []
    @State private var query = ""
    @State private var notice: String?
    @State private var work: Task<Void, Never>?
    @State private var pendingRemoval: StoryCharacterCardArchive.Summary?
    @State private var packTarget: StoryCharacterCardArchive.Summary?
    @State private var showingOfflineBuilder = false
    @State private var export: StoryCardExport?
    @State private var format = "json"
    @State private var exporting = false

    init(service: LibraryService? = nil, currentPlayer: StoryPersona? = nil,
         onUse: ((StoryPersona) -> Void)? = nil, onSelect: @escaping (StoryTavernCard) -> Void) {
        self.service = service
        self.currentPlayer = currentPlayer
        self.onUse = onUse
        self.onSelect = onSelect
    }

    private var visible: [StoryCharacterCardArchive.Summary] {
        summaries.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.creator.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            StoryCastForm { appearance in
                Section {
                    Button { chooseFile() } label: {
                        HStack(spacing: 12) {
                            YueSeal(systemImage: "square.and.arrow.down", appearance: appearance, selected: true)
                            Text("导入并添加到本局").font(LibraryAppearance.bookTitleFont)
                                .foregroundStyle(appearance.foreground)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 48)
                    }
                    .buttonStyle(YuePressStyle())
                    .accessibilityIdentifier("story.cast.importCard")
                    Button { chooseFile(addToSession: false) } label: { Label("只导入卡库", systemImage: "tray.and.arrow.down") }
                        .accessibilityIdentifier("story.cast.importOnly")
                    Button { showingOfflineBuilder = true } label: {
                        Label("单独运行 HTML 构建器", systemImage: "hammer")
                    }
                    .accessibilityIdentifier("story.card.builder.open")
                    if work != nil { ProgressView() }
                    if let notice { Text(notice).font(.footnote) }
                } footer: {
                    Text("支持 JSON、PNG、APNG 与 CHARX。完整原件存入本机卡库，编辑角色不会改动原件。")
                }
                .listRowBackground(appearance.surface)
                Section {
                    let results = visible
                    if results.isEmpty {
                        Label(query.isEmpty ? "还没有导入角色卡。" : "没有找到匹配的角色卡。",
                              systemImage: query.isEmpty ? "person.crop.square" : "magnifyingglass")
                            .font(.callout).foregroundStyle(appearance.secondary)
                    }
                    ForEach(results) { card in row(card, appearance: appearance) }
                } header: {
                    Text("本机角色卡 · \(summaries.count)")
                } footer: {
                    Text("轻点角色名预览，点加号选用。要附入美化包，请打开卡片右侧菜单。")
                }
                .listRowBackground(appearance.surface)
            }
            .disabled(work != nil)
            .searchable(text: $query, prompt: "查找人物或作者")
            .navigationTitle("角色卡库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { await refresh() }
        }
        .sheet(item: $handoff.pickerAttempt, onDismiss: { handoff.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt: attempt, coordinator: handoff.coordinator(for: attempt))
        }
        .sheet(item: $packTarget, onDismiss: { Task { await refresh() } }) { card in
            StoryCharacterCardPackView(card: card)
        }
        .sheet(isPresented: $showingOfflineBuilder) { StoryOfflineBuilderView() }
        .fileExporter(isPresented: $exporting, document: export, contentType: .data, defaultFilename: "character-card.\(format)") { result in
            export = nil
            switch result {
            case .success: notice = "已导出原始角色卡。"
            case .failure: notice = "原件未导出。"
            }
        }
        .confirmationDialog("从本机卡库删除原件？", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { row in
            Button("删除本机原件", role: .destructive) { remove(row) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("这张卡的原件和专属玩家身份将一并删除。已带入故事的角色、身份和独立模板会保留。") }
        .onDisappear { work?.cancel(); handoff.reset() }
    }

    private func row(_ card: StoryCharacterCardArchive.Summary, appearance: LibraryAppearance) -> some View {
        StoryFittingRow(stackedSpacing: 6) {
            NavigationLink {
                StoryCharacterCardPreview(
                    service: service, cardID: card.id, currentPlayer: currentPlayer,
                    onAdd: { selected in onSelect(selected); dismiss() }, onUse: onUse
                )
            } label: {
                HStack(spacing: 10) {
                    StoryCardPortrait(id: card.id)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(card.name.isEmpty ? "未命名角色" : card.name)
                            .font(LibraryAppearance.bookTitleFont).foregroundStyle(appearance.foreground)
                        Text([card.format.uppercased(), card.creator].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(appearance.secondary)
                        Text(card.importedAt.formatted(date: .numeric, time: .standard))
                            .font(.caption2).foregroundStyle(appearance.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("story.card.preview")
            HStack(spacing: 2) {
                Button { select(id: card.id) } label: {
                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(appearance.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(YuePressStyle())
                .accessibilityLabel("直接使用「\(card.name)」")
                Menu {
                    Button("用美化包生成新版（静态）") { packTarget = card }
                    Button("单独运行 HTML 构建器（另选卡）") { showingOfflineBuilder = true }
                    Button("导出原始文件") { exportOriginal(card) }
                    Button("删除原件", role: .destructive) { pendingRemoval = card }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                .accessibilityLabel("角色卡操作")
            }
        }
    }

    private func refresh() async {
        do {
            let data = try await StoryCharacterCardArchive.shared.summaries()
            try Task.checkCancellation()
            summaries = data
        } catch is CancellationError {
        } catch { notice = "读取角色卡库失败。" }
    }

    private func chooseFile(addToSession: Bool = true) {
        handoff.present(kind: .characterCard, allowedExtensions: ["json", "png", "apng", "charx"]) { _, result in
            switch result {
            case .selected(let url): select(url: url, addToSession: addToSession)
            case .unsupported: notice = "请选择 JSON、PNG、APNG 或 CHARX 角色卡。"
            case .unavailable: notice = "文件暂不可读，请重试。"
            case .cancelled: break
            }
        }
    }

    private func select(id: String? = nil, url: URL? = nil, addToSession: Bool = true) {
        guard work == nil else { return }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let card: StoryTavernCard
                if let id { card = try await StoryCharacterCardArchive.shared.load(id: id) }
                else if let url { card = try await StoryCharacterCardArchive.shared.importCard(at: url) }
                else { return }
                try Task.checkCancellation()
                if !addToSession {
                    await refresh()
                    query = ""
                    notice = "已存入卡库，当前故事没有改动。"
                    return
                }
                onSelect(card)
                dismiss()
            } catch is CancellationError {
            } catch { notice = "无法读取角色卡。请核对文件内容、卡片元数据和本机存储空间。" }
        }
    }

    private func exportOriginal(_ card: StoryCharacterCardArchive.Summary) {
        guard work == nil else { return }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let data = try await StoryCharacterCardArchive.shared.original(id: card.id)
                try Task.checkCancellation()
                format = card.format
                export = StoryCardExport(data)
                exporting = true
            } catch is CancellationError {
            } catch { notice = "原件不可读或校验失败，未导出。" }
        }
    }

    private func remove(_ card: StoryCharacterCardArchive.Summary) {
        guard work == nil else { return }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                try await StoryCharacterCardArchive.shared.remove(id: card.id)
                await refresh()
            } catch { notice = "原件未删除，请重试。" }
        }
    }
}
