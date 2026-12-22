import Foundation
import ReaderDomain
import SwiftUI

struct StoryWorldBookPrivateImport: Identifiable {
    let id = UUID()
    let entries: [StoryWorldBookEntry]
    let sessionID: UUID?
}

@MainActor
struct StoryWorldBookImportReview: View {
    let pending: StoryWorldBookPrivateImport
    let store: LibraryStore
    let didSave: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source: StoryWorldBookExportSource?
    @State private var target: StoryWorldBook.Owner?
    @State private var consent = false
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("文件中有原本仅特定角色或玩家身份可见的设定。原身份不会随文件迁移，请为这 \(pending.entries.count) 条设定选择新的适用对象。")
                    if let source {
                        let choices = StoryWorldBookOwnerOptions(session: source.session).choices.filter { source.allows($0.id) }
                        Picker("适用对象", selection: $target) {
                            Text("请选择").tag(Optional<StoryWorldBook.Owner>.none)
                            ForEach(choices) { item in Text(item.label).tag(Optional(item.id)) }
                        }
                        .pickerStyle(.navigationLink)
                        .onChange(of: target) { _ in consent = false }
                        if let target, !target.isIdentityBound {
                            Toggle(target == .global ? "允许所有对话使用这些设定" : "允许本局所有成员使用这些设定", isOn: $consent)
                        }
                    } else if !failed { ProgressView() }
                    if pending.sessionID == nil {
                        Text("这里仅能导入到全局。要为单个讲者或玩家身份保留，请取消并在对应对话中导入。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if failed { Text("未导入。请检查当前对话和身份后重新选取文件。") }
                }
                Section("导入预览") {
                    ForEach(pending.entries.indices, id: \.self) { index in
                        let entry = pending.entries[index]
                        let name = entry.name ?? ""
                        DisclosureGroup(name.isEmpty ? "第 \(index + 1) 条" : name) {
                            StorySelectablePassage(title: "世界书条目", text: entry.content).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("重新指定世界书归属")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入", action: save)
                        .disabled(busy || failed || target == nil || (target?.isIdentityBound != true && !consent))
                        .accessibilityIdentifier("story.worldBook.import.confirmOwner")
                }
            }
            .task(id: pending.id) {
                do { source = try await store.storyWorldBookExportSource(sessionID: pending.sessionID) }
                catch { failed = true }
            }
            .interactiveDismissDisabled(busy)
        }
        .storyAutoSheetChrome()
    }

    private func save() {
        guard let target, target.isIdentityBound || consent else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let count = try await store.importScopedStoryWorldBook(pending.entries, owner: target, sessionID: pending.sessionID)
                didSave(count)
                dismiss()
            } catch {
                failed = true
            }
        }
    }
}
