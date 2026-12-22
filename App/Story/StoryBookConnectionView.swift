import ReaderDomain
import SwiftUI

/// Reuse the launch pickers. Switching the book clears the previous chapter
/// and preview together, including when the old read is still outstanding.
@MainActor
struct StoryBookConnectionView: View {
    let service: LibraryService
    let session: StorySession
    let turns: [StoryTurn]
    let routeActive: Bool
    let onCreated: (StorySession) -> Void

    @State private var books: [LibraryBook] = []
    @State private var selectedID: String?
    @State private var chapters: [StoryOpeningChapter] = []
    @State private var chapter: StoryOpeningChapter?
    @State private var preview: StoryBookConnectionPreview?
    @State private var pureTavern: Bool
    @State private var scope = StoryReferenceScope.openingOnly
    @State private var fetchingBooks = true
    @State private var fetchingChapters = false
    @State private var issue: String?
    @State private var chapterIssue = false
    @State private var work: Task<Void, Never>?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(service: LibraryService, session: StorySession, turns: [StoryTurn], routeActive: Bool,
         onCreated: @escaping (StorySession) -> Void) {
        self.service = service
        self.session = session
        self.turns = turns
        self.routeActive = routeActive
        self.onCreated = onCreated
        _pureTavern = State(initialValue: session.isPureTavern)
    }

    private var book: LibraryBook? { books.first { $0.id == selectedID } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("保留原聊天，在新分支中接入一本书。已有 \(turns.count) 幕、人物、候选和开场白会一起带过去。")
                    Text("未发送的草稿只留在原聊天。本次使用期间切回可继续编辑，App 重启后清空。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("阅读进度不变。新分支会关联所选版本，以后删除这本书也会删除关联的故事。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("小说背景") {
                    if fetchingBooks { ProgressView("正在读取书架…") }
                    else if books.isEmpty { Text("书架还是空的。导入一本 TXT 或 EPUB 后就可以接续。") }
                    else {
                        NavigationLink {
                            StoryOpeningBookPicker(books: books, selected: selectedID, onSelect: chooseBook)
                        } label: {
                            LabeledContent("小说", value: book?.title ?? "选择书籍")
                        }
                        if let book {
                            Text("\(book.format.rawValue.uppercased()) · \(LibraryBookMetrics.editionSummary(for: book))")
                                .font(.footnote).foregroundStyle(.secondary)
                            if fetchingChapters { ProgressView("正在读取目录…") }
                            if !chapters.isEmpty {
                                NavigationLink {
                                    StoryOpeningChapterPicker(chapters: chapters, selection: Binding(
                                        get: { chapter },
                                        set: { value in
                                            if value != chapter { chapter = value; preview = nil; issue = nil }
                                        }
                                    ))
                                } label: {
                                    LabeledContent("章节", value: chapter?.title ?? "默认开篇")
                                }
                            } else if chapterIssue {
                                Text("暂时读不到这本书的目录，可以先预览默认开篇。").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .disabled(work != nil)
                if let book {
                    Section {
                        Picker("本局玩法", selection: $pureTavern) {
                            Text("纯酒馆").tag(true)
                            Text("阅境增强").tag(false)
                        }.pickerStyle(.segmented)
                        if !pureTavern {
                            Picker("原著参考", selection: $scope) {
                                ForEach(StoryReferenceScope.allCases, id: \.self) { choice in
                                    Text(choice.title).tag(choice)
                                }
                            }
                        }
                        Text(referenceNote).font(.footnote).foregroundStyle(.secondary)
                    }.disabled(work != nil)
                    Section("带入模型上下文的原文") {
                        if let preview {
                            Text(preview.excerpt).textSelection(.enabled)
                            Text("此段会作为原著背景保存，不替换任何一条已写好的对话。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let issue { Text(issue).foregroundStyle(.secondary) }
                        if work != nil { ProgressView(saving ? "创建分支中…" : "正在核对原文…") }
                        else if let preview {
                            Button("创建分支并切入") { connect(preview) }
                                .accessibilityIdentifier("story.connectBook.create")
                        } else {
                            Button("预览所选原文") { inspect(book, chapter: chapter) }
                                .accessibilityIdentifier("story.connectBook.preview")
                        }
                    }
                } else if let issue {
                    Section { Text(issue).foregroundStyle(.secondary) }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("从小说接续")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { work?.cancel(); dismiss() }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
            .task { await loadBooks() }
            .task(id: selectedID) { await loadChapters() }
            .onChange(of: routeActive) { active in if !active { work?.cancel() } }
            .onDisappear { work?.cancel() }
        }
        .storyAutoSheetChrome()
    }

    private var referenceNote: String {
        if pureTavern || scope == .openingOnly { return "只带入预览的节选，不自动检索其他章节。" }
        switch scope {
        case .guarded: return "除已选节选外，超过已保存阅读位置的命中会标为保密。未读原文仍可能发给所选模型。"
        case .throughReading: return "除已选节选外，只检索上次保存的阅读位置之前的文字。没有可靠进度时不额外检索。"
        case .unrestricted: return "后续对话可从全书检索，可能包含尚未读到的情节。"
        case .openingOnly: return "只带入预览的节选。"
        }
    }

    private func loadBooks() async {
        guard fetchingBooks else { return }
        do {
            let list = try await service.store.books()
            try Task.checkCancellation()
            books = list
        } catch {
            guard !Task.isCancelled else { return }
            issue = "书架暂时不可用，请关闭后重新打开。"
        }
        fetchingBooks = false
    }

    private func chooseBook(_ id: String?) {
        guard selectedID != id else { return }
        issue = nil
        chapter = nil
        chapters = []
        chapterIssue = false
        fetchingChapters = id != nil
        preview = nil
        selectedID = id
    }

    private func loadChapters() async {
        guard let book, fetchingChapters else { return }
        defer { if !Task.isCancelled, selectedID == book.id { fetchingChapters = false } }
        do {
            let result = try await service.storyOpeningChapters(for: book)
            guard !Task.isCancelled, selectedID == book.id else { return }
            chapters = result
        } catch {
            guard !Task.isCancelled, selectedID == book.id else { return }
            chapterIssue = true
        }
    }

    private func inspect(_ book: LibraryBook, chapter: StoryOpeningChapter?) {
        guard routeActive, work == nil else { return }
        issue = nil
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let result = try await service.previewStoryBookConnection(session: session, turns: turns, book: book, chapter: chapter)
                guard !Task.isCancelled, routeActive, book.id == selectedID, chapter == self.chapter else { return }
                preview = result
            } catch {
                guard !Task.isCancelled else { return }
                issue = "未能取得这段原文。请核对章节、书籍和当前聊天后重试。"
            }
        }
    }

    private func connect(_ input: StoryBookConnectionPreview) {
        guard routeActive, work == nil, input.book.id == selectedID, input.chapter == chapter else { return }
        saving = true
        issue = nil
        work = Task { @MainActor in
            defer { work = nil; saving = false }
            do {
                let branch = try await service.connectStoryBook(input, pureTavern: pureTavern, references: .init(scope: scope))
                guard !Task.isCancelled, routeActive else { return }
                onCreated(branch)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                issue = "未能接入这本书。请重新核对当前聊天和原文后再创建。"
            }
        }
    }
}
