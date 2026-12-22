import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

private struct StoryWorldBookDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor
struct StoryWorldBookExportButton: View {
    let store: LibraryStore
    let sessionID: UUID?

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Label("按范围导出世界书", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("story.worldBook.export")
        .sheet(isPresented: $isPresented) {
            StoryWorldBookExportSheet(store: store, sessionID: sessionID)
        }
    }
}

@MainActor
struct StoryWorldBookExportSheet: View {
    typealias Group = StoryWorldBookExportSource.Group
    let store: LibraryStore
    let sessionID: UUID?
    var initialGroup: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var source: StoryWorldBookExportSource?
    @State private var owner = StoryWorldBook.Owner.global
    @State private var group = Group.all
    @State private var selected = Set<String>()
    @State private var extras = false
    @State private var preview: StoryWorldBookExportPreview?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                if let source {
                    selection(source)
                } else if message == nil {
                    ProgressView("正在读取世界书")
                }
                if let message {
                    Section {
                        Text(message)
                        Button("重新读取") { Task { await load() } }
                    }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("导出酒馆世界书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .disabled(busy)
            .task(id: sessionID) { await load() }
            .sheet(item: $preview) { review in
                StoryWorldBookReviewSheet(store: store, preview: review,
                    scope: StoryWorldBookOwnerOptions(session: source?.session).label(review.owner))
            }
        }
        .storyAutoSheetChrome()
    }

    @ViewBuilder
    private func selection(_ source: StoryWorldBookExportSource) -> some View {
        let rows = source.matching(owner: owner, group: group)
        let choices = StoryWorldBookOwnerOptions(session: source.session).choices.filter { source.allows($0.id) }
        Section {
            Picker("导出范围", selection: Binding(get: { owner }, set: { next in
                owner = next
                group = .all
                selectOrdinary(source.matching(owner: next))
            })) {
                ForEach(choices) { choice in Text(choice.label).tag(choice.id) }
            }
            .pickerStyle(.navigationLink)
            Picker("分组", selection: $group) {
                ForEach(source.groups(for: owner), id: \.self) { value in
                    Text(label(value)).tag(value)
                }
            }
            .pickerStyle(.navigationLink)
            .onChange(of: group) { _ in selectOrdinary(source.matching(owner: owner, group: group)) }
        } footer: {
            Text(sessionID == nil
                 ? "这里只列出全局共用条目。专属设定请进入对应对话，切换到原讲者或玩家身份后导出。"
                 : "每次只导出一种归属。本局和全局共用范围均不含专属条目。只列出当前讲者、原卡及玩家身份对应的专属范围。")
        }
        Section {
            if rows.contains(where: { $0.hasPortableAuthorFields && selected.contains($0.id) }) {
                Toggle("附带作者扩展字段", isOn: $extras)
                Text("仅保留可识别为数据的额外字段。扩展可能含有私人备注，请在预览中核对。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                prepare(source, rows: rows)
            } label: {
                Label("预览已选 \(selected.count) 条", systemImage: "doc.text.magnifyingglass")
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("story.worldBook.export.preview")
        } footer: {
            Text("默认包含停用条目并保留开关。防剧透条目默认不选，酒馆不会执行阅境的防剧透或身份限制。")
        }
        Section {
            if rows.isEmpty { Text("这个范围下没有条目。").foregroundStyle(.secondary) }
            else {
                HStack {
                    Button("选中已启用") { selectOrdinary(rows.filter(\.enabled)) }
                    Spacer()
                    Button("清空选择") { selected.removeAll() }
                }.buttonStyle(.borderless)
                ForEach(rows) { row in
                    Button { toggle(row.id) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading, spacing: 4) {
                                if let name = row.triggers?.label, !name.isEmpty { Text(name).font(.headline) }
                                Text(row.content).lineLimit(2).foregroundStyle(.primary)
                                Text((row.groupName ?? "未分组") + (row.enabled ? " · 启用" : " · 停用")
                                     + (row.spoilerGuard ? " · 防剧透" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityValue(selected.contains(row.id) ? "已选" : "未选")
                }
            }
        } header: { Text("设定 · \(rows.count) 条") }
    }

    private func label(_ value: Group) -> String {
        switch value {
        case .all: return "全部分组"
        case .ungrouped: return "未分组"
        case .named(let name): return "分组 · " + name
        }
    }

    private func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    private func selectOrdinary(_ rows: [StoryWorldBookRecord]) {
        selected = Set(rows.filter { !$0.spoilerGuard }.map(\.id))
        extras = false
    }

    private func load() async {
        busy = true
        defer { busy = false }
        do {
            let fresh = try await store.storyWorldBookExportSource(sessionID: sessionID, legacyGroups: StoryWorldBookGroupSettings.loadMap())
            try Task.checkCancellation()
            source = fresh
            if let initialGroup, !initialGroup.isEmpty {
                let preferredOwners: [StoryWorldBook.Owner] = sessionID == nil ? [.global] : [.session, .global]
                let matchedOwner = preferredOwners.first { candidate in
                    fresh.groups(for: candidate).contains(.named(initialGroup))
                }
                owner = matchedOwner ?? (sessionID == nil ? .global : .session)
                group = fresh.groups(for: owner).contains(.named(initialGroup)) ? .named(initialGroup) : .all
            } else {
                owner = sessionID == nil ? .global : .session
                group = .all
            }
            selectOrdinary(fresh.matching(owner: owner, group: group))
            message = nil
        } catch is CancellationError {} catch {
            source = nil
            message = "暂时无法读取本局及条目。"
        }
    }

    private func prepare(_ source: StoryWorldBookExportSource, rows: [StoryWorldBookRecord]) {
        busy = true
        message = nil
        let includes = extras && rows.contains { $0.hasPortableAuthorFields && selected.contains($0.id) }
        Task {
            defer { busy = false }
            do {
                preview = try await store.previewStoryWorldBookExport(from: source, owner: owner, group: group,
                    selecting: selected, includeAuthorFields: includes, legacyGroups: StoryWorldBookGroupSettings.loadMap())
            } catch {
                self.source = nil
                message = "范围或内容可能已变化，请重新读取后再选。"
            }
        }
    }
}

@MainActor
private struct StoryWorldBookReviewSheet: View {
    let store: LibraryStore
    let preview: StoryWorldBookExportPreview
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false
    @State private var checking = false
    @State private var exporting = false
    @State private var document: StoryWorldBookDocument?
    @State private var message: String?

    private var requiresConsent: Bool {
        preview.owner.isIdentityBound || preview.includesAuthorFields || preview.rows.contains(where: \.spoilerGuard)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("文件内容") {
                    Text(scope)
                    Text("共 \(preview.rows.count) 条，含停用 \(preview.rows.filter { !$0.enabled }.count) 条、防剧透 \(preview.rows.filter(\.spoilerGuard).count) 条")
                    Text("JSON 会包含所选正文、关键词、分组、角色筛选条件和触发设置。不会写入本机归属标识、聊天记录或触发历史。")
                    if preview.includesAuthorFields { Text("已附带作者扩展字段。") }
                    NavigationLink("核对完整 JSON") {
                        ScrollView {
                            Text(verbatim: String(decoding: preview.data, as: UTF8.self))
                                .font(.system(.footnote, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading).padding()
                        }.navigationTitle("文件预览")
                    }
                }
                Section {
                    Text("这是明文文件。酒馆中的其他角色可能读取所有内容。阅境的按幕扫描和防剧透设置只在回导时恢复。")
                    if requiresConsent {
                        Toggle("已核对专属内容或额外字段，同意写入文件", isOn: $acknowledged)
                    }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    Button("选择保存位置", action: confirm)
                        .disabled(checking || exporting || (requiresConsent && !acknowledged))
                        .accessibilityIdentifier("story.worldBook.export.confirm")
                }
                Section("条目明细") {
                    ForEach(preview.rows) { row in
                        let name = row.triggers?.label ?? ""
                        DisclosureGroup(name.isEmpty ? row.groupName ?? "世界书条目" : name) {
                            StorySelectablePassage(title: "世界书条目", text: row.content).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("核对世界书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
        }
        .storyAutoSheetChrome()
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "world-info") { result in
            document = nil
            switch result {
            case .success: message = "已保存世界书 JSON。"
            case .failure: message = "未保存，请检查目标位置。"
            }
        }
    }

    private func confirm() {
        checking = true
        Task {
            defer { checking = false }
            do {
                let bytes = try await store.confirmStoryWorldBookExport(preview, legacyGroups: StoryWorldBookGroupSettings.loadMap())
                document = StoryWorldBookDocument(bytes)
                exporting = true
            } catch {
                message = "内容或归属已变化，未导出。请关闭并重新打开导出面板。"
            }
        }
    }
}
