import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

struct StoryDataBankExcerptView: View {
    let excerpt: StoryDataBankExcerpt

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: excerpt.item.title).font(.subheadline.weight(.semibold))
            Text(excerpt.item.scopeDescription + " · " + excerpt.position)
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(verbatim: excerpt.text).font(.callout).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct StoryDataBankView: View {
    let service: LibraryService
    let session: StorySession
    let initialQuery: String
    let appearance: LibraryAppearance

    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: StoryDataBankSnapshot?
    @State private var query = ""
    @State private var matches: [StoryDataBankExcerpt]?
    @State private var amount = ""
    @State private var unlimited = false
    @State private var editing: Edition?
    @State private var deleting: StoryDataBankItem?
    @State private var failure: String?
    @State private var operation: Task<Void, Never>?
    @State private var importText = false

    fileprivate struct Edition: Identifiable {
        let id = UUID()
        let original: StoryDataBankItem?
        let title: String
        let text: String
    }

    private var busy: Bool { operation != nil }
    private var amountValue: Int? { Int(amount.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var countChanged: Bool {
        guard let snapshot else { return false }
        return unlimited ? snapshot.relatedCount != nil : amountValue != snapshot.relatedCount
    }

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.secondary)
                        Button("重新读取") { perform { try await reload() } }
                    }
                }
                Section {
                    Button {
                        editing = .init(original: nil, title: "", text: "")
                    } label: { Label("新建笔记", systemImage: "square.and.pencil") }
                    Button { importText = true } label: { Label("从文件导入文本", systemImage: "doc.badge.plus") }
                } footer: {
                    Text("支持纯文本、Markdown 和 JSON 等文本文件。导入时只读取你选择的文件。资料作为原文引用，不执行宏或脚本。")
                }
                if let snapshot {
                    documents(snapshot)
                    if !snapshot.items.isEmpty {
                        options(snapshot)
                        trial
                    }
                }
                if busy { ProgressView("正在处理资料…") }
            }
            .storyToolSurface(appearance)
            .navigationTitle("资料库与引用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .disabled(busy)
            .fileImporter(isPresented: $importText, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    perform {
                        let source = try await service.inspectStoryDocument(at: url)
                        try Task.checkCancellation()
                        editing = .init(original: nil, title: source.title, text: source.text)
                    }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { failure = "文件选择未完成。" }
                }
            }
            .sheet(item: $editing) { edition in
                StoryDocumentEditor(edition: edition, speaker: snapshot?.speakerScope, store: service.store,
                                    session: session) {
                    perform { try await reload() }
                }
            }
            .confirmationDialog("从资料库移除？", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { item in
                Button("移除资料", role: .destructive) {
                    perform {
                        try await service.store.removeStoryDocument(item, for: session)
                        try await reload()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text("「\(item.title)」将从「\(item.scopeDescription)」移除。共享资料会影响引用它的其他聊天。原文件和已有对话将保留。")
            }
        }
        .tint(appearance.accent)
        .preferredColorScheme(appearance.controlColorScheme)
        .onAppear {
            guard snapshot == nil, !busy else { return }
            query = initialQuery
            perform { try await reload() }
        }
        .onDisappear { operation?.cancel() }
    }

    private func documents(_ snapshot: StoryDataBankSnapshot) -> some View {
        Section {
            if snapshot.items.isEmpty {
                Text("新建一份资料，或给当前人物添加专属设定。").foregroundStyle(.secondary)
            }
            ForEach(snapshot.items) { item in
                Button {
                    perform {
                        let text = try await service.store.storyDocumentText(item, for: session)
                        try Task.checkCancellation()
                        editing = .init(original: item, title: item.title, text: text)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: icon(item.scope)).foregroundStyle(appearance.accent)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.title).font(.body.weight(.medium))
                            Text(item.scopeDescription + " · " + item.mode.label)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(allowsFullSwipe: false) {
                    Button(role: .destructive) { deleting = item } label: { Label("移除", systemImage: "trash") }
                }
                .contextMenu { Button("移除资料", role: .destructive) { deleting = item } }
            }
        } header: { Text("本局与「\(session.characterName)」 · \(snapshot.active.count) 份启用") }
        footer: {
            Text("仅列出当前讲者可用的资料及停用项。群聊自动换人时按实际讲者重选。新分支复制本局资料，后续可独立修改。")
        }
    }

    private func icon(_ scope: StoryDataBankScope) -> String {
        switch scope {
        case .chat: return "bubble.left"
        case .character: return "person.crop.circle"
        case .global: return "globe"
        }
    }

    private func options(_ snapshot: StoryDataBankSnapshot) -> some View {
        Section {
            Toggle("带入所有命中段落", isOn: $unlimited)
            if !unlimited {
                HStack {
                    Text("最多引用段数")
                    TextField("段数", text: $amount).multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad).monospacedDigit()
                }
            }
            if countChanged {
                Button("保存本局检索设置") {
                    let newCount = unlimited ? nil : amountValue
                    perform {
                        try await service.store.setStoryDocumentCount(newCount, for: session)
                        try await reload()
                    }
                }
                .disabled(!unlimited && (amountValue ?? 0) < 1)
            }
        } header: { Text("按内容检索") } footer: {
            Text("在本机按相邻汉字和词语匹配所有启用的资料，优先选相关片段，再按原文顺序排列。全文资料单独带入。实际发送会占用模型上下文。")
        }
    }

    private var trial: some View {
        Section {
            TextField("试试人名、地点或本轮行动", text: $query, axis: .vertical)
                .onChange(of: query) { _ in matches = nil }
            Button("试查将引用的段落") {
                let keyword = query
                perform {
                    let result = try await service.store.storyDocumentMatches(for: session, query: keyword)
                    try Task.checkCancellation()
                    if keyword == query { matches = result.excerpts }
                }
            }
            .disabled(countChanged)
            if let matches {
                if matches.isEmpty { Text("本次没有引用片段。").foregroundStyle(.secondary) }
                ForEach(matches) { StoryDataBankExcerptView(excerpt: $0) }
            }
        } header: { Text("本机试查") } footer: {
            Text("试查只使用上面的文字。真正续写时若没有新输入，会用上一条可见消息检索。带入的内容可在发送预览中展开核对。")
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        failure = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { failure = (error as? StoryDataBankError)?.errorDescription ?? "资料库操作未完成，请重新读取。" }
        }
    }

    private func reload() async throws {
        let loaded = try await service.store.storyDataBank(for: session)
        try Task.checkCancellation()
        snapshot = loaded
        amount = loaded.relatedCount.map(String.init) ?? ""
        unlimited = loaded.relatedCount == nil
        matches = nil
    }
}

@MainActor
private struct StoryDocumentEditor: View {
    let edition: StoryDataBankView.Edition
    let speaker: String?
    let store: LibraryStore
    let session: StorySession
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var text: String
    @State private var scope: StoryDataBankScope
    @State private var mode: StoryDataBankMode
    @State private var size: String
    @State private var failure: String?
    @State private var saving = false
    @State private var confirmMove = false

    init(edition: StoryDataBankView.Edition, speaker: String?, store: LibraryStore, session: StorySession,
         saved: @escaping () -> Void) {
        self.edition = edition
        self.speaker = speaker
        self.store = store
        self.session = session
        self.saved = saved
        _title = State(initialValue: edition.title)
        _text = State(initialValue: edition.text)
        _scope = State(initialValue: edition.original?.scope ?? .chat)
        _mode = State(initialValue: edition.original?.mode ?? .related)
        _size = State(initialValue: String(edition.original?.blockSize ?? 512))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("资料标题", text: $title)
                    Picker("可用范围", selection: $scope) {
                        Text("仅本局").tag(StoryDataBankScope.chat)
                        if let speaker { Text(speaker).tag(StoryDataBankScope.character) }
                        Text("所有聊天").tag(StoryDataBankScope.global)
                    }
                    Picker("参与方式", selection: $mode) {
                        ForEach(StoryDataBankMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    if mode == .related {
                        HStack {
                            Text("每段目标字数")
                            TextField("字数", text: $size).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                } footer: {
                    Text("原卡资料可跨聊天共享，手写人物仅跟随本局成员。台词、参考资料或已发出的内容可能被同场其他人物看到。")
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                Section("正文") {
                    TextEditor(text: $text).frame(minHeight: 260)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            }
            .navigationTitle(edition.original == nil ? "添加资料" : "编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let original = edition.original, original.scope != scope { confirmMove = true }
                        else { save() }
                    }.disabled(saving)
                }
            }
            .confirmationDialog("更改资料共享范围？", isPresented: $confirmMove, titleVisibility: .visible) {
                Button("移至「\(scope.rawValue)」") { save() }
                Button("取消", role: .cancel) {}
            } message: { Text("原范围将移除这条资料，新范围的聊天可以引用当前内容。") }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving else { return }
        let amount = mode == .related ? Int(size.trimmingCharacters(in: .whitespacesAndNewlines)) : (edition.original?.blockSize ?? 512)
        guard let amount, amount > 0 else { failure = StoryDataBankError.invalidSize.errorDescription; return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await store.saveStoryDocument(text, title: title, mode: mode, scope: scope,
                                                  blockSize: amount, replacing: edition.original, for: session)
                saved()
                dismiss()
            } catch {
                failure = (error as? StoryDataBankError)?.errorDescription ?? "保存失败，原资料未改动。"
            }
        }
    }
}
