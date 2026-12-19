import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

struct StoryChatExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    let filename: String
    init(_ data: Data, mode: StoryChatExportMode = .complete) {
        self.data = data
        filename = mode == .withHearing ? "yuejing-hearing.jsonl" : "chat.jsonl"
    }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw StoryChatFileError.unreadable }
        data = contents
        filename = "chat.jsonl"
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct StoryChatImportView: View {
    let service: LibraryService
    let onOpen: (StorySession) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var picker = StoryDocumentPickerHandoff()
    @State private var work: Task<Void, Never>?
    @State private var source: StoryChatImport?
    @State private var title = ""
    @State private var cast = StoryCast()
    @State private var bindingActor: StoryCastMember?
    @State private var linked: [UUID: StoryChatDependencyPreview.Card] = [:]
    @State private var dependencies: StoryChatDependencyPreview?
    @State private var notice: String?
    @State private var restoreHearing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(action: choose) {
                        Label(source == nil ? "选择酒馆聊天文件" : "换一个文件", systemImage: "doc.badge.plus")
                    }
                    .disabled(work != nil)
                    .accessibilityIdentifier("story.chat.pick")
                    if work != nil { ProgressView() }
                    if let notice { Text(notice).foregroundStyle(.secondary) }
                } footer: {
                    Text("读取 SillyTavern 的 JSONL。原文件保持不变，导入后另存为一局，不调用模型。")
                }

                if let source, let dependencies {
                    preview(source)
                    hearingOptions(source)
                    if !restoreHearing {
                        StoryChatDependencySection(preview: dependencies, selection: dependencies.selection(in: cast, linked: linked))
                        actors(source)
                    }
                    Section {
                        Button(restoreHearing ? "还原知情并打开" : (source.containsHearingArchive ? "仅导入聊天，不还原知情" : "导入并打开"), action: create)
                            .disabled(work != nil || (restoreHearing ? source.hearingPreview == nil : !cast.isValid))
                            .accessibilityIdentifier("story.chat.commit")
                    } footer: {
                        Text(restoreHearing
                            ? "按文件顺序新建本局人物，同名人物各自保留。不会应用本次另选的卡或授予插件权限。导入后可在「玩家与群聊角色」中绑定卡片。"
                            : "普通导入不恢复角色知情限制。需要时请在继续生成前重新设置。聊天中的脚本配置和附件引用不会自动安装。")
                    }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("导入酒馆聊天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { work?.cancel(); dismiss() } }
            }
        }
        .storyAutoSheetChrome()
        .sheet(item: $picker.pickerAttempt, onDismiss: { picker.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt: attempt, coordinator: picker.coordinator(for: attempt))
        }
        .sheet(item: $bindingActor) { member in
            StoryCardLibraryView(service: service) { card in
                guard let index = cast.members.firstIndex(where: { $0.id == member.id }) else { return }
                cast.members[index].card = card.fields
                cast.members[index].includeWorldBook = true
                linked[member.id] = .init(card)
            }
        }
        .onDisappear { work?.cancel() }
    }

    private func preview(_ source: StoryChatImport) -> some View {
        Section("导入预览") {
            TextField("对话标题", text: $title).disabled(work != nil)
            LabeledContent("玩家", value: displayName(source.playerName, fallback: "已隐藏署名"))
            LabeledContent("消息", value: "\(source.messageCount) 条")
            LabeledContent("其他候选", value: "\(source.alternateCount) 条")
        }
    }

    @ViewBuilder
    private func hearingOptions(_ source: StoryChatImport) -> some View {
        if let preview = source.hearingPreview {
            Section {
                Toggle("还原角色知情和原名单", isOn: $restoreHearing)
                    .disabled(work != nil)
                    .accessibilityIdentifier("story.chat.restoreHearing")
                Text("包含候选在内，未听到 \(preview.absent) 项，转述 \(preview.reports) 项。")
                if preview.unassigned > 0 {
                    Text("\(preview.unassigned) 条没有知情限制的发言仅保留原署名，无法确认对应人物。")
                }
                DisclosureGroup("查看原名单（\(preview.names.count) 人）") {
                    ForEach(preview.names.indices, id: \.self) { index in
                        Text(verbatim: "\(index + 1) · " + displayName(preview.names[index], fallback: "已隐藏署名"))
                    }
                }
            } header: {
                Text("阅境知情迁移")
            } footer: {
                Text("消息和候选与文件中的校验值一致。校验不能证明文件来源。请只还原可信文件，转述会在对应角色生成时发给模型。")
            }
        } else if source.containsHearingArchive {
            Section("阅境知情迁移") {
                Text("文件的消息、候选或人物记录无法核对，知情规则不会还原。可重新选择原文件，或只导入聊天。")
            }
        }
    }

    private func actors(_ source: StoryChatImport) -> some View {
        let names = source.originalActorNames
        return Section {
            ForEach(Array(cast.members.enumerated()), id: \.element.id) { index, member in
                if names.indices.contains(index) {
                    let original = names[index]
                    let binding = linked[member.id]
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: "\(index + 1) · " + displayName(original, fallback: "已隐藏署名")).font(.headline)
                        Button { bindingActor = member } label: {
                            Label(binding == nil ? "选择本机角色卡" : "更换角色卡", systemImage: "person.crop.circle.badge.plus")
                        }
                        .buttonStyle(.borderless)
                        if let binding {
                            Text(verbatim: "本次绑定 · " + displayName(member.card.name, fallback: "已隐藏卡名"))
                            Text("正则 \(binding.regexRules) 条 · 助手脚本 \(binding.helperScripts) 条")
                                .font(.footnote).foregroundStyle(.secondary)
                            if binding.embedded {
                                Toggle("带入内置世界书（\(binding.entries) 条）", isOn: includeBook(member.id))
                                    .accessibilityIdentifier("story.chat.includeBook")
                            }
                            Button("解除本次绑定", role: .destructive) {
                                guard let slot = cast.members.firstIndex(where: { $0.id == member.id }) else { return }
                                cast.members[slot].card = StoryCastMember(name: original).card
                                cast.members[slot].includeWorldBook = true
                                linked[member.id] = nil
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            Toggle("启用阅境剧情增强", isOn: Binding(get: { !cast.isPureTavern }, set: { cast.isPureTavern = !$0 }))
        } header: {
            Text("讲者与本次绑定")
        } footer: {
            Text("未绑定也可导入。讲者按文件头与消息署名整理，同名署名可能合并。缺少有效署名时使用占位讲者。原消息署名保持不变。只有选中的内置世界书会随新局保存。")
        }
        .disabled(work != nil)
    }

    private func includeBook(_ id: UUID) -> Binding<Bool> {
        Binding(get: { cast.members.first { $0.id == id }?.includeWorldBook ?? false }, set: { selected in
            guard let index = cast.members.firstIndex(where: { $0.id == id }) else { return }
            cast.members[index].includeWorldBook = selected
        })
    }

    private func displayName(_ raw: String, fallback: String) -> String {
        // Names are untrusted too. Never turn imported labels into links or Markdown.
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.range(of: #"[^\p{L}\p{M}\p{N} ·_.・-]"#, options: .regularExpression) == nil,
              value.range(of: #"(?i)(?:^|[ ._-])(?:sk-|rk-|AIza|gh[pousr]_|github_pat_|bearer|token|secret|password|api[ _-]?key)"#,
                          options: .regularExpression) == nil else { return fallback }
        return value
    }

    private func choose() {
        picker.present(kind: .chatJSONL, allowedExtensions: ["jsonl", "json", "ndjson", "txt"]) { _, result in
            switch result {
            case .selected(let url): read(url)
            case .unsupported: notice = "请选择逐行 JSON 格式的聊天文件。"
            case .unavailable: notice = StoryChatFileError.unreadable.localizedDescription
            case .cancelled: break
            }
        }
    }

    private func read(_ url: URL) {
        notice = nil
        source = nil
        restoreHearing = false
        dependencies = nil
        linked = [:]
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let loaded = try await service.inspectStoryChat(at: url)
                let inspected = try await loaded.dependencyPreview()
                try Task.checkCancellation()
                var roster = StoryCast(playerName: loaded.playerName, characterName: loaded.characterName)
                for name in loaded.originalActorNames.dropFirst() {
                    roster.add(.init(name: name))
                }
                title = displayName(loaded.characterName, fallback: "导入对话")
                cast = roster
                dependencies = inspected
                source = loaded
            } catch is CancellationError {
            } catch let failure as StoryChatFileError { notice = failure.errorDescription }
            catch { notice = "无法核对聊天文件，请检查文件格式并重新选择。" }
        }
    }

    private func create() {
        guard let source, dependencies != nil, work == nil,
              (restoreHearing ? source.hearingPreview != nil : cast.isValid) else { return }
        let restore = restoreHearing
        let selectedCast = restore ? nil : cast
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let saved = try await service.store.importStoryChat(source, title: title, cast: selectedCast,
                                                                    restoreHearing: restore)
                guard !Task.isCancelled else { return }
                onOpen(saved)
            } catch is CancellationError {
            } catch { notice = "导入未完成。请检查本机存储和所选的角色卡后重试。" }
        }
    }
}
