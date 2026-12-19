import ReaderDomain
import SwiftUI

struct StoryTranscriptEditor: View {
    let service: LibraryService
    let session: StorySession
    let routeActive: Bool
    let created: (StorySession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var plan: StoryTranscriptPlan?
    @State private var errorText: String?
    @State private var confirming = false
    @State private var saving = false
    @State private var reloadID = UUID()
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if let plan {
                    editor(plan)
                        .storyAutoToolSurface()
                } else if let errorText {
                    VStack(spacing: 16) {
                        Text(errorText).foregroundStyle(.secondary)
                        Button("重新读取") { reloadID = UUID() }
                    }.padding()
                } else {
                    ProgressView("正在读取消息…")
                }
            }
            .navigationTitle("整理消息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("另存分支") { confirming = true }
                        .disabled(plan?.hasChanges != true || saving || !routeActive)
                }
            }
            .task(id: reloadID) {
                errorText = nil
                do {
                    let value = try await service.storyTranscriptPlan(for: session)
                    guard !Task.isCancelled, routeActive else { return }
                    plan = value
                } catch {
                    if !Task.isCancelled { errorText = error.localizedDescription }
                }
            }
            .confirmationDialog("另存整理后的分支？", isPresented: $confirming, titleVisibility: .visible) {
                Button("另存并打开") { save() }
                Button("返回调整", role: .cancel) {}
            } message: {
                if let plan {
                    Text("保留 \(plan.lines.count) 条消息，其中 \(plan.excludedCount) 条不发给模型，\(plan.removedCount) 条仅留在原局。重排后的摘要、变量和插件状态从第 \(plan.prefix) 幕结束处重新接续。")
                }
            }
        }
        .storyAutoSheetChrome()
        .interactiveDismissDisabled(saving)
        .onDisappear { saveTask?.cancel() }
        .onChange(of: routeActive) { active in if !active { saveTask?.cancel() } }
    }

    private func editor(_ current: StoryTranscriptPlan) -> some View {
        List {
            Section {
                Text("拖动右侧手柄调整顺序。轻点眼睛，让消息留在画面里但不进入模型上下文。删除只影响新分支。")
                    .font(.callout)
                if current.hasChanges {
                    Text(current.prefix == 0 ? "新分支从开场重新接续。" : "新分支继承前 \(current.prefix) 幕的状态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("还原本次调整") { plan?.reset() }
                }
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                    Button("从存档重新载入") { plan = nil; reloadID = UUID() }
                }
                if saving { ProgressView("正在创建分支…") }
            }
            Section {
                ForEach(current.lines) { line in
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            if let index = plan?.lines.firstIndex(where: { $0.id == line.id }) {
                                plan?.lines[index].excluded.toggle()
                            }
                        } label: {
                            Image(systemName: line.excluded ? "eye.slash" : "eye")
                                .frame(width: 38, height: 40)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(line.excluded ? "允许发送给模型" : "排除这条消息")
                        VStack(alignment: .leading, spacing: 5) {
                            Text("原第 \(line.turn.sequence) 幕 · \(line.byline(in: session))")
                                .font(.caption).foregroundStyle(.secondary)
                            StorySelectablePassage(title: "原第 \(line.turn.sequence) 幕", text: line.text)
                                .foregroundStyle(line.excluded ? Color.secondary : Color.primary)
                            if line.excluded { Text("不发送").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                .onMove { offsets, destination in plan?.lines.move(fromOffsets: offsets, toOffset: destination) }
                .onDelete { offsets in plan?.lines.remove(atOffsets: offsets) }
            } header: {
                Text("消息 · \(current.lines.count)")
            } footer: {
                Text("从第一处改动起，只沿用原文、署名和候选回复。改动后的消息不会重跑插件或调用模型。")
            }
        }
        .environment(\.editMode, .constant(.active))
        .disabled(saving)
    }

    private func save() {
        guard let plan, plan.hasChanges, routeActive, !saving else { return }
        saving = true
        errorText = nil
        saveTask = Task { @MainActor in
            defer { saving = false; saveTask = nil }
            do {
                let child = try await service.forkStory(reordering: plan)
                guard !Task.isCancelled, routeActive else { return }
                created(child)
                dismiss()
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}
