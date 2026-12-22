import Foundation
import ReaderDomain
import SwiftUI

/// Card-first and entirely blank conversations share this local, cancellable setup. A book
/// is only opened after the user binds it. The existing novel character builder stays separate.
@MainActor
struct StoryTavernLaunchView: View {
    let service: LibraryService
    let books: [LibraryBook]
    let onOpen: (StorySession) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var presetDisabled = false
    @State private var cast: StoryCast
    @State private var prefill: StoryPlayerPrefill
    @State private var resolvedPlayer: PlayerKey?
    @State private var playerSource: String?
    @State private var playerRevision = UUID()
    @State private var title = ""
    @State private var premise = ""
    @State private var bookID: String?
    @State private var chapter: StoryOpeningChapter?
    @State private var chapters: [StoryOpeningChapter] = []
    @State private var loadingChapters = false
    @State private var chapterIssue = false
    @State private var greetingID = "automatic"
    @State private var customGreeting = ""
    @State private var issue: String?
    @State private var creation: Task<Void, Never>?

    init(service: LibraryService, books: [LibraryBook], card: StoryTavernCard? = nil,
         onOpen: @escaping (StorySession) -> Void) {
        self.service = service
        self.books = books
        self.onOpen = onOpen
        var initial = StoryCast()
        if let card { initial.add(StoryCastMember(card: card.fields)) }
        _cast = State(initialValue: initial)
        _prefill = State(initialValue: StoryPlayerPrefill(placeholder: initial.personas[0]))
    }

    private struct PlayerKey: Equatable {
        let cardID: String?
        let revision: UUID
    }

    private var playerKey: PlayerKey { .init(cardID: cast.speaker?.card.sourceID, revision: playerRevision) }
    private var playerReady: Bool { prefill.manual || resolvedPlayer == playerKey }

    private var editor: Binding<StoryCast> {
        Binding(get: { cast }, set: { next in
            prefill.recordEdit(next)
            cast = next
        })
    }

    private var book: LibraryBook? { books.first { $0.id == bookID } }
    private var opening: String? {
        switch greetingID {
        case "none": return nil
        case "custom": return customGreeting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customGreeting
        case "automatic": return cast.greetings.first?.text
        default: return cast.greetings.first { $0.id == greetingID }?.text
        }
    }

    var body: some View {
        NavigationStack {
            StoryCastForm { appearance in
                StoryCastEditor(service: service, appearance: appearance, cast: editor, creating: true, hasBuild: false,
                                playerSource: prefill.manual ? "本局指定" : (playerReady ? playerSource : "正在匹配玩家身份…"),
                                onDefaultsChanged: { playerRevision = UUID() })
                openingSection(appearance)
                backgroundSection.listRowBackground(appearance.surface)
                Section {
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(appearance.sealAccent)
                    }
                    Button { start() } label: {
                        HStack(spacing: 8) {
                            if creation != nil {
                                ProgressView().tint(appearance.page)
                            } else {
                                Image(systemName: "text.bubble").accessibilityHidden(true)
                            }
                            Text(creation == nil ? "开始聊天" : "正在创建…").font(.headline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(appearance.page)
                        .background(appearance.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .yueMotion(value: creation != nil)
                    }
                    .buttonStyle(YuePressStyle())
                    .listRowInsets(EdgeInsets())
                    .disabled(!canStart)
                    .accessibilityIdentifier("story.tavern.start")
                } footer: {
                    Text("在本机创建新局。不会为你生成开场，也不会修改阅读位置。")
                }
                .listRowBackground(Color.clear)
            }
            .disabled(creation != nil)
            .navigationTitle("自由开局")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(creation != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始") { start() }.disabled(!canStart)
                }
            }
        }
        .storyAutoSheetChrome()
        .interactiveDismissDisabled(creation != nil)
        .onChange(of: cast.speaker?.id) { _ in
            if greetingID != "custom" && greetingID != "none" { greetingID = "automatic" }
        }
        .onChange(of: cast.greetings) { rows in
            if !["custom", "none", "automatic"].contains(greetingID), !rows.contains(where: { $0.id == greetingID }) {
                greetingID = "automatic"
            }
        }
        .task(id: bookID) { await loadChapters() }
        .task(id: playerKey) { await matchPlayer(playerKey) }
        .onDisappear { creation?.cancel() }
    }

    private var canStart: Bool {
        playerReady && cast.isValid && creation == nil && (bookID == nil || book != nil) && !loadingChapters
    }

    private func matchPlayer(_ key: PlayerKey) async {
        guard !prefill.manual else { return }
        let suggestion: StoryPlayerSuggestion?
        let label: String?
        do {
            suggestion = try await StoryCharacterCardArchive.shared.suggestedPlayer(for: key.cardID)
            label = suggestion.map { $0.cardID == nil ? "全局默认" : "起始讲者的默认身份" }
        } catch is CancellationError {
            return
        } catch {
            suggestion = nil
            label = "无法读取默认身份，请在本局指定。"
        }
        guard !Task.isCancelled, playerKey == key, !prefill.manual else { return }
        var next = cast
        if prefill.apply(suggestion, for: key.cardID, to: &next) {
            cast = next
            playerSource = label
            resolvedPlayer = key
        }
    }

    private func openingSection(_ appearance: LibraryAppearance) -> some View {
        Section {
            let greetings = cast.greetings
            Picker("第一条消息", selection: $greetingID) {
                Text(greetings.isEmpty ? "自动（留空）" : "自动（首个可用开场）").tag("automatic")
                ForEach(greetings) { choice in Text(choice.title).tag(choice.id) }
                Text("自定义开场").tag("custom")
                Text("不使用开场").tag("none")
            }
            .accessibilityIdentifier("story.config.card.greetingPicker")
            if greetingID == "custom" {
                TextField("输入开场，支持 {{char}} 和 {{user}}", text: $customGreeting, axis: .vertical)
                    .accessibilityIdentifier("story.tavern.customGreeting")
            }
            if let opening {
                StoryGreetingPreview(appearance: appearance, speaker: cast.speaker?.card.promptName ?? "执笔者",
                                     text: cast.renderGreeting(opening), options: greetings, selection: $greetingID)
                if greetingID != "custom" {
                    Button {
                        customGreeting = opening
                        greetingID = "custom"
                    } label: { Label("复制为自定义开场", systemImage: "square.and.pencil") }
                }
            } else {
                Text("不写序幕，直接由你发出第一条消息。").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("开场") }
        .listRowBackground(appearance.surface)
    }

    private var backgroundSection: some View {
        Section {
            if bookID == nil {
                TextField("对话标题（可留空）", text: $title)
            }
            TextField("剧情前提或导演说明（可留空）", text: $premise, axis: .vertical)
                .accessibilityIdentifier("story.tavern.premise")
            NavigationLink {
                StoryOpeningBookPicker(books: books, selected: bookID) { next in
                    guard next != bookID else { return }
                    chapter = nil
                    chapters = []
                    chapterIssue = false
                    loadingChapters = next != nil
                    bookID = next
                }
            } label: {
                LabeledContent("小说背景", value: book?.title ?? "不绑定小说")
            }
            .accessibilityIdentifier("story.tavern.book")
            if bookID != nil {
                if let book {
                    Text("\(book.format.rawValue.uppercased()) · \(LibraryBookMetrics.editionSummary(for: book))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if loadingChapters {
                    ProgressView("正在读取本地目录…")
                } else if chapterIssue {
                    Text("目录读取失败。可改用默认开篇、换书或解除绑定。").font(.footnote).foregroundStyle(.secondary)
                } else if !chapters.isEmpty {
                    NavigationLink {
                        StoryOpeningChapterPicker(chapters: chapters, selection: $chapter)
                    } label: {
                        LabeledContent("开局章节", value: chapter?.title ?? "默认开篇")
                    }
                    .accessibilityIdentifier("story.tavern.chapter")
                }
            }
        } header: {
            Text("背景与前提")
        } footer: {
            if bookID != nil {
                Text("所选章节的本地节选作为背景。删除这本小说会一并删除本局。")
            } else {
                Text("无需书架书籍，也可以只用角色卡，或从空白对话开始。")
            }
        }
    }

    private func loadChapters() async {
        guard let book else { loadingChapters = false; return }
        loadingChapters = true
        defer { if !Task.isCancelled && bookID == book.id { loadingChapters = false } }
        do {
            let items = try await service.storyOpeningChapters(for: book)
            guard !Task.isCancelled, bookID == book.id else { return }
            chapters = items
        } catch {
            guard !Task.isCancelled, bookID == book.id else { return }
            chapterIssue = true
        }
    }

    private func start() {
        guard canStart, let player = cast.activePersona else { return }
        let activeID = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = cast.applying(to: StoryCharacterProfile())
        let selected = book
        let greeting = opening
        issue = nil
        creation = Task { @MainActor in
            defer { creation = nil }
            do {
                let session = try await service.startStory(
                    book: selected, roleKind: .original, roleName: player.name, premise: premise,
                    presetID: presetDisabled || activeID.isEmpty ? nil : activeID,
                    profile: profile, customOpening: greeting, chapter: chapter, title: title
                )
                try Task.checkCancellation()
                StoryHaptics.commitSuccess()
                dismiss()
                onOpen(session)
            } catch is CancellationError {
            } catch StoryLaunchError.missingOpening {
                issue = "无法准确定位这一章的正文。请选择其他章节，或解除小说绑定。"
            } catch let error as StoryPresetStorageError {
                issue = error.errorDescription ?? "请检查当前预设。"
            } catch let error as StoryLaunchError {
                issue = error.errorDescription ?? "未创建对话。"
            } catch {
                issue = "未创建对话。请核对小说版本、角色资料与本机存储空间。"
            }
        }
    }
}

@MainActor
struct StoryOpeningBookPicker: View {
    let books: [LibraryBook]
    let selected: String?
    let onSelect: (String?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Button { onSelect(nil); dismiss() } label: {
                HStack { Text("不绑定小说"); Spacer(); if selected == nil { Image(systemName: "checkmark") } }
            }
            let results = books.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
            if results.isEmpty {
                Text(books.isEmpty ? "书架还没有小说，可直接开始对话。" : "没有匹配的小说。").foregroundStyle(.secondary)
            }
            ForEach(results) { book in
                Button { onSelect(book.id); dismiss() } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title)
                            Text([book.format.rawValue.uppercased(), LibraryBookMetrics.volumeLabel(for: book),
                                  LibraryBookMetrics.editionSummary(for: book)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected == book.id { Image(systemName: "checkmark") }
                    }
                }
                .accessibilityIdentifier("story.tavern.book.\(book.id)")
            }
        }
        .navigationTitle("小说背景")
        .searchable(text: $query, prompt: "查找小说")
    }
}

@MainActor
struct StoryOpeningChapterPicker: View {
    let chapters: [StoryOpeningChapter]
    @Binding var selection: StoryOpeningChapter?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Button { selection = nil; dismiss() } label: {
                HStack { Text("默认开篇"); Spacer(); if selection == nil { Image(systemName: "checkmark") } }
            }
            ForEach(chapters.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { choice in
                Button { selection = choice; dismiss() } label: {
                    HStack {
                        Text("\(choice.index + 1)").monospacedDigit().foregroundStyle(.secondary)
                        Text(choice.title)
                        Spacer()
                        if selection == choice { Image(systemName: "checkmark") }
                    }
                }
            }
        }
        .navigationTitle("选择开局章节")
        .searchable(text: $query, prompt: "查找章节名")
    }
}
