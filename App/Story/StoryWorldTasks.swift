import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// A model request includes the complete validation snapshot for the eventual
/// send. Pass only a reference through the sheet and navigation hierarchy.
private final class StoryWorldRequestPreview: Identifiable, Sendable {
    let request: StoryWorldRequest
    var id: UUID { request.id }

    init(_ request: StoryWorldRequest) { self.request = request }
}

struct StoryWorldAssistButton: View {
    let sessionID: UUID
    let characterID: UUID?
    let kind: StoryTaskKind
    @Environment(\.storyWorldAccess) private var access
    @State private var preparation: Task<Void,Never>?
    @State private var draft: StoryWorldRequestPreview?
    @State private var message: String?

    init(sessionID: UUID, characterID: UUID) {
        self.sessionID = sessionID
        self.characterID = characterID
        kind = .people
    }
    init(sessionID: UUID, kind: StoryTaskKind) {
        self.sessionID = sessionID
        self.kind = kind
        characterID = nil
    }

    var body: some View {
        if let service = access.service(for:sessionID) {
            VStack(alignment:.leading,spacing:5) {
                Button {
                    prepare(service)
                } label: {
                    Label(preparation != nil ? "正在准备…" : "预览\(kind.title)请求", systemImage:icon)
                }
                .disabled(preparation != nil)
                .accessibilityIdentifier("story.world.preview.\(kind.rawValue)")
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            .sheet(item:$draft) { preview in
                StoryWorldReview(service:service, preview:preview, done:{ result in message = result })
                    .id(preview.id)
            }
            .onDisappear { preparation?.cancel() }
        }
    }

    private var icon: String {
        switch kind {
        case .people: "person.crop.circle.badge.plus"
        case .worldBook: "books.vertical"
        default: "globe.asia.australia"
        }
    }
    private func prepare(_ service: LibraryService) {
        guard preparation == nil else { return }
        message = nil
        preparation = Task { @MainActor in
            defer { preparation = nil }
            do {
                let request = try await service.previewWorldRequest(sessionID:sessionID, kind:kind, personID:characterID)
                guard !Task.isCancelled else { return }
                draft = StoryWorldRequestPreview(request)
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? StoryTaskProblem {
                case .disabled:
                    message = kind == .people
                        ? "请先在故事设置的「世界与场记」中开启增强和人物档案更新。"
                        : "请先在故事设置的「世界与场记」中开启增强和世界推进。"
                case .noEvidence:
                    switch kind {
                    case .world: message = "暂时无法准备这次推演。可以先记下有参与者的约定，或为离场人物补上目标。"
                    case .worldBook: message = "本幕还没有可整理的公开剧情。"
                    default: message = "当前人物没有可补充的资料。"
                    }
                case .notReady: message = "请先完成一幕剧情，再回来预览。"
                default: message = StoryAuxiliaryModelFailure.safeMessage(for:error)
                }
            }
        }
    }
}

private struct StoryWorldReview: View {
    private enum Document: Hashable { case instructions, input }

    let service: LibraryService
    let preview: StoryWorldRequestPreview
    private var request: StoryWorldRequest { preview.request }
    let done: (String) -> Void
    var repreview: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var running: Task<Void,Never>?
    @State private var suggestion: StoryWorldBookSuggestion?
    @State private var message: String?
    @State private var needsPreview = false
    @State private var documents: [Document] = []
    @State private var pending: Document = .input
    @State private var warnBeforeReading = false

    var body: some View {
        NavigationStack(path:$documents) {
            List {
                Section {
                    LabeledContent("模型",value:request.model)
                    LabeledContent("服务",value:request.host)
                    LabeledContent("本局",value:"第 \(request.turn) 幕")
                } footer: {
                    if request.isAssistanceRetry {
                        Text("确认后只向所选服务发送一次请求，重试未完成的部分。不会重发正文或更改剧情。手动重试不限次数，不占自动额度，每次发送都可能计费。")
                    } else {
                        Text("确认后会向所选服务发送一次辅助文字请求，可能产生费用。不会重发正文或更改剧情。")
                    }
                }
                if let suggestion {
                    Section("世界书建议") {
                        Text(suggestion.keywords.joined(separator:" · ")).font(.headline)
                        Text(suggestion.content).textSelection(.enabled)
                        Text("本幕依据").font(.caption).foregroundStyle(.secondary)
                        Text(suggestion.evidence).textSelection(.enabled)
                        Button("采用为本局新条目") { adopt(suggestion) }
                            .disabled(running != nil)
                    }
                } else {
                    previewActions
                    Section {
                        if running != nil { ProgressView("正在处理") }
                        else if needsPreview {
                            if let repreview {
                                Button("重新预览未完成项", action:repreview)
                                    .accessibilityIdentifier("story.world.retry.refresh")
                            } else {
                                Button("返回") { dismiss() }
                            }
                        } else {
                            Button(message == nil ? "确认发送一次" : "再发送一次") { send() }
                                .accessibilityIdentifier("story.world.send")
                        }
                    } footer: {
                        if request.includesWorld {
                            Text("场外动向留在世界年鉴。人物的推测和客观进展分开保存。")
                        } else if request.includesPeople {
                            Text("保留已写好和已锁定的资料。新细节会标出智能补全来源。")
                        }
                    }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle(request.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for:Document.self) { document in
                switch document {
                case .instructions: StoryWorkshopSourceText(title:"任务说明", source:.text(request.instructions))
                case .input: StoryWorkshopSourceText(title:"发送的资料", source:.text(request.input))
                }
            }
            .confirmationDialog("请求原文可能剧透",isPresented:$warnBeforeReading,titleVisibility:.visible) {
                Button("仍要查看原文") { documents.append(pending) }
                Button("保留悬念",role:.cancel) {}
            } message: {
                Text("原文可能包含未公开的事件、人物的私下计划和判断。你可以直接发送，无需查看原文。")
            }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(running == nil ? "返回" : "取消任务") { running?.cancel(); dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(running != nil)
        .onDisappear { running?.cancel() }
    }

    private var previewActions: some View {
        Section {
            Button { inspect(.instructions) } label: {
                Label("查看任务说明", systemImage:"doc.text")
            }
            .accessibilityIdentifier("story.world.instructions")
            Button { inspect(.input) } label: {
                Label("查看发送的资料", systemImage:"doc.plaintext")
            }
            .accessibilityIdentifier("story.world.input")
        } header: {
            if request.includesWorld { Label("请求原文可能剧透",systemImage:"eye.slash") }
        } footer: {
            if request.includesWorld { Text("展开前会再提醒你。无需阅读原文也能发送。") }
        }
        .disabled(running != nil || (request.isAssistanceRetry && needsPreview))
    }

    /// Never vary the warning, icons or accessibility labels with the presence,
    /// size or contents of private events. Each opening needs its own choice.
    private func inspect(_ document: Document) {
        if request.includesWorld {
            pending = document
            warnBeforeReading = true
        } else {
            documents.append(document)
        }
    }

    private func send() {
        guard running == nil, !needsPreview else { return }
        message = nil
        running = Task { @MainActor in
            defer { running = nil }
            do {
                if request.isAssistanceRetry {
                    let complete = try await service.retryStoryAssistance(request)
                    guard !Task.isCancelled else { return }
                    if complete {
                        dismiss()
                    } else {
                        needsPreview = true
                        message = "已保留核实过的结果。还有部分工作未完成，请重新预览后再决定是否发送。"
                    }
                    return
                }
                let result = try await service.sendWorldRequest(request)
                guard !Task.isCancelled else { return }
                if let result { suggestion = result }
                else { done("已完成\(request.kind.title)。"); dismiss() }
            } catch StoryGenerationError.busy {
                guard !Task.isCancelled else { return }
                needsPreview = true
                message = "本幕已有任务在排队或处理中，这次没有发送。等它结束或取消后，请重新预览。"
            } catch StoryTaskProblem.changed {
                guard !Task.isCancelled else { return }
                needsPreview = true
                message = request.isAssistanceRetry
                    ? "剧情、身份或设置已变化，请重新预览当前待办。"
                    : "剧情、身份或设置已变化，旧结果不会写入。请返回重新预览。"
            } catch {
                if !Task.isCancelled { message = StoryAuxiliaryModelFailure.safeMessage(for:error) }
            }
        }
    }

    private func adopt(_ value: StoryWorldBookSuggestion) {
        guard running == nil else { return }
        running = Task { @MainActor in
            defer { running = nil }
            do {
                try await service.store.adoptWorldSuggestion(value)
                guard !Task.isCancelled else { return }
                done("已添加到本局世界书。")
                dismiss()
            } catch {
                if !Task.isCancelled { message = StoryAuxiliaryModelFailure.safeMessage(for:error) }
            }
        }
    }
}

/// Owned by the list or the notice container, never a transient row. A partial
/// write may replace the row while the player is still reading the result.
struct StoryAssistanceRetrySheet: View {
    let sessionID: UUID
    let item: StoryPendingAssistance
    @Environment(\.storyWorldAccess) private var access
    @Environment(\.dismiss) private var dismiss
    @State private var revision = 0
    @State private var preview: StoryWorldRequestPreview?
    @State private var problem: String?

    var body: some View {
        Group {
            if let service = access.service(for:sessionID), let preview {
                StoryWorldReview(service:service, preview:preview, done:{ _ in }, repreview:refresh)
                    .id(preview.id)
            } else {
                NavigationStack {
                    List {
                        if access.service(for:sessionID) == nil {
                            Text("请返回当前故事重新查看。")
                        } else if let problem {
                            Text(problem)
                            Button("重新预览未完成项", action:refresh)
                        } else {
                            ProgressView("正在核对待办")
                        }
                    }
                    .navigationTitle(item.kind.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction) {
                            Button("返回") { dismiss() }
                        }
                    }
                }
            }
        }
        .task(id:revision) { await load(revision) }
    }

    private func refresh() {
        preview = nil
        problem = nil
        revision &+= 1
    }

    private func load(_ expected: Int) async {
        guard let service = access.service(for:sessionID), preview == nil else { return }
        do {
            let current: StoryPendingAssistance
            if expected == 0 {
                current = item
            } else {
                let failures = try await service.failedStoryAssistance(sessionID:sessionID)
                guard !Task.isCancelled, expected == revision else { return }
                guard let latest = failures.first(where:{ $0.kind == item.kind && $0.canRetry }) else {
                    problem = "当前没有这类可重试的失败项，请返回查看任务详情。"
                    return
                }
                current = latest
            }
            let request = try await service.previewStoryAssistanceRetry(current, sessionID:sessionID)
            guard !Task.isCancelled, expected == revision else { return }
            guard request.isAssistanceRetry, request.sessionID == sessionID,
                  request.kind == item.kind else { throw StoryTaskProblem.changed }
            preview = StoryWorldRequestPreview(request)
        } catch {
            guard !Task.isCancelled, expected == revision else { return }
            problem = StoryAuxiliaryModelFailure.safeMessage(for:error)
        }
    }
}

/// The ledger describes past attempts. A fresh read of the branch is the only
/// source for what is still owed, including after a restart or a rewind.
private struct StoryWorldTaskReport {
    let sessionID: UUID
    let turn: Int
    let status: StoryTaskScheduler.Snapshot
    let pending: [StoryPendingAssistance]?
}

/// The overview and the pushed list have independent visibility lifetimes.
/// Read only while visible, and scope both the request and its result.
private struct StoryWorldTaskFeed: ViewModifier {
    let sessionID: UUID
    let turn: Int
    @Binding var report: StoryWorldTaskReport?
    @Environment(\.storyWorldAccess) private var access
    @State private var visible = false
    @State private var revision = 0

    func body(content: Content) -> some View {
        let service = access.service(for:sessionID)
        let request = visible && service != nil
            ? StoryWorldRefresh(sessionID:sessionID, turn:turn, revision:revision) : nil
        content
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .task(id:request) {
                guard let request, let service else { return }
                let status = await StoryTaskScheduler.shared.snapshot(sessionID:sessionID, turn:turn)
                guard !Task.isCancelled else { return }
                let pending = try? await service.pendingStoryAssistance(sessionID:sessionID)
                guard !Task.isCancelled, visible, request.revision == revision else { return }
                report = StoryWorldTaskReport(sessionID:sessionID, turn:turn, status:status, pending:pending)
            }
            .onReceive(NotificationCenter.default.publisher(for:StoryTaskScheduler.didChange).receive(on:DispatchQueue.main)) { note in
                if visible, note.object == nil || (note.object as? UUID) == sessionID { revision &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for:LibraryService.storyAssistanceDidChange)
                .receive(on:DispatchQueue.main)) { note in
                if visible, note.object as? UUID == sessionID { revision &+= 1 }
            }
    }
}

struct StoryWorldQueueSection: View {
    let sessionID: UUID
    let turn: Int
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @State private var report: StoryWorldTaskReport?

    var body: some View {
        Section {
            NavigationLink {
                StoryWorldTaskList(sessionID: sessionID, turn: turn, settings: $settings, appearance: appearance)
                    .id(sessionID)
            } label: {
                summary
            }
            .accessibilityIdentifier("story.world.jobs")
            .modifier(StoryWorldTaskFeed(sessionID:sessionID, turn:turn, report:$report))
            if let report, report.sessionID == sessionID, report.turn == turn {
                let status = report.status
                Button {
                    Task { await StoryTaskScheduler.shared.pause(!status.paused, sessionID:sessionID) }
                } label: {
                    Label(status.paused ? "继续本局后台任务" : "暂停本局后台任务",systemImage:status.paused ? "play" : "pause")
                }
                .accessibilityIdentifier("story.world.pause")
            }
        } header: { Text("后台任务") }
        .listRowBackground(appearance.surface)
    }

    private var summary: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Label("任务与用量", systemImage:"list.bullet.rectangle")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                if let report, report.sessionID == sessionID, report.turn == turn {
                    let status = report.status
                    if status.paused {
                        Text("已暂停")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    } else if status.running > 0 || status.waiting > 0 {
                        Text("进行中 \(status.running) · 排队 \(status.waiting)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.accent)
                    } else {
                        Text("空闲")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                }
            }
            if let report, report.sessionID == sessionID, report.turn == turn {
                let status = report.status
                let pendingCount = report.pending?.count ?? 0
                if pendingCount > 0 {
                    Text("有 \(pendingCount) 类待办可查看或重试")
                        .font(.footnote)
                        .foregroundStyle(appearance.accent)
                } else {
                    Text("本幕已用自动额度 · 文字 \(status.textAttempts) 次 · 图片 \(status.imageAttempts) 次")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
            } else {
                ProgressView("读取本局任务").controlSize(.small)
            }
        }
    }
}

struct StoryWorldTaskList: View {
    let sessionID: UUID
    let turn: Int
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @Environment(\.storyWorldAccess) private var access
    @State private var report: StoryWorldTaskReport?
    @State private var retry: StoryPendingAssistance?

    var body: some View {
        List {
            if access.service(for:sessionID) == nil {
                Text(access.sessionID == sessionID && access.pure
                     ? "本局使用纯酒馆模式。切换到阅境增强后，可在这里查看辅助任务、预算与模型。"
                     : "本局已切换，请返回当前故事查看。").foregroundStyle(.secondary)
            } else if let report, report.sessionID == sessionID, report.turn == turn {
                controls(report.status)
                pendingSection(report.pending)
                Section {
                    if report.status.entries.isEmpty {
                        Text("本次使用还没有请求记录。").foregroundStyle(appearance.secondary)
                    }
                    ForEach(report.status.entries) { job in StoryWorldTaskRow(job:job) }
                } header: { Text("近期请求记录") } footer: {
                    Text("保留最近 100 条记录，待办状态以上方为准；实际费用请以服务商账单为准。")
                }
                .listRowBackground(appearance.surface)
            } else {
                ProgressView("读取本局任务")
                    .listRowBackground(appearance.surface)
            }
        }
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("任务与用量")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(StoryWorldTaskFeed(sessionID:sessionID, turn:turn, report:$report))
        .sheet(item:$retry) { item in
            StoryAssistanceRetrySheet(sessionID:sessionID, item:item)
                .tint(appearance.accent)
        }
    }

    private func controls(_ status: StoryTaskScheduler.Snapshot) -> some View {
        Section {
            StoryToolHeading(appearance: appearance, icon: status.paused ? "pause.circle" : "chart.bar",
                             title: status.paused ? "后台已暂停" : "进行中 \(status.running) · 排队 \(status.waiting)",
                             detail: "本幕自动请求 · 文字 \(status.textAttempts) 次，图片 \(status.imageAttempts) 次")
                .accessibilityIdentifier("story.activity.summary")
            NavigationLink {
                StoryWorldBudget(settings: $settings, appearance: appearance)
            } label: {
                HStack(spacing: 12) {
                    StorySettingIcon(name: "slider.horizontal.3", appearance: appearance)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("模型与策略")
                        Text("\(settings.strategy.title) · 自动辅助、预算与重试")
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    }
                }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("story.activity.budget")
            Button {
                Task { await StoryTaskScheduler.shared.pause(!status.paused, sessionID: sessionID) }
            } label: {
                Label(status.paused ? "继续本局后台任务" : "暂停本局后台任务", systemImage: status.paused ? "play" : "pause")
            }
            .accessibilityIdentifier("story.activity.pause")
        } footer: {
            Text("暂停后已发请求会继续，正文对话与手动操作不受影响。")
        }
        .listRowBackground(appearance.surface)
    }

    @ViewBuilder
    private func pendingSection(_ pending: [StoryPendingAssistance]?) -> some View {
        if let pending {
            if !pending.isEmpty {
                Section {
                    ForEach(pending) { item in
                        StoryWorldPendingRow(sessionID:sessionID, item:item, retry:{ retry = item })
                    }
                } header: { Text("待处理项") } footer: {
                    Text("待办会随剧情与设置重新核对，点开查看不会发送请求。")
                }
                .listRowBackground(appearance.surface)
            } else {
                Section {
                    Text("本局暂无待办。").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
            }
        } else {
            Section {
                Text("暂时无法读取本局待办，请返回后重新打开。").foregroundStyle(appearance.secondary)
            }
            .listRowBackground(appearance.surface)
        }
    }
}

private struct StoryWorldPendingRow: View {
    let sessionID: UUID
    let item: StoryPendingAssistance
    let retry: () -> Void
    @Environment(\.storyWorldAccess) private var access
    @State private var confirming: StoryPendingAssistance?
    @State private var message: String?

    var body: some View {
        VStack(alignment:.leading, spacing:5) {
            VStack(alignment:.leading, spacing:5) {
                Label(item.kind.title, systemImage:"clock").font(.headline)
                Text(item.sinceTurn > 0 ? "自第 \(item.sinceTurn) 幕起" : "自开场起")
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim:item.detail).font(.subheadline)
            }
            .accessibilityElement(children:.combine)
            .accessibilityIdentifier("story.world.pending.\(item.kind.rawValue)")
            if item.canRetry {
                Button("重试\(item.kind.title)", action:retry)
                    .buttonStyle(.borderless)
                    .frame(minHeight:44)
                    .accessibilityHint("预览后再确认发送")
                    .accessibilityIdentifier("story.world.retry.\(item.kind.rawValue)")
            }
            if item.canSkipStage {
                Text("可以选用上下文更长的辅助模型，或保留待办，等下一幕重新核对。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("跳过这次阶段整理") { confirming = item }
                    .buttonStyle(.borderless)
                    .frame(minHeight:44)
                    .confirmationDialog("跳过这次整理？", isPresented:Binding(
                        get:{ confirming != nil }, set:{ if !$0 { confirming = nil } }
                    ), titleVisibility:.visible, presenting:confirming) { shown in
                        Button("仅跳过这次", role:.destructive) { skip(shown) }
                        Button("保留待办", role:.cancel) {}
                    } message: { shown in
                        Text("只取消第 \(shown.sinceTurn) 幕起的这次待办。正文、已保存的摘要和其他任务都会保留。之后仍按原间隔整理。")
                    }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical,4)
        .onChange(of:item) { _ in message = nil; confirming = nil }
    }

    private func skip(_ shown: StoryPendingAssistance) {
        guard let service = access.service(for:sessionID) else { return }
        Task { @MainActor in
            do {
                try await service.skipDeferredStage(shown, sessionID:sessionID)
            } catch StoryTaskProblem.changed {
                message = "这项待办已变化，请核对最新状态。"
            } catch {
                message = "暂时无法更新，待办仍保留。"
            }
        }
    }
}

private struct StoryWorldTaskRow: View {
    let job: StoryTaskScheduler.Entry
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let header = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment:.leading, spacing:4))
            : AnyLayout(HStackLayout(alignment:.firstTextBaseline, spacing:8))
        VStack(alignment:.leading,spacing:6) {
            header {
                Text(verbatim:job.title).font(.headline)
                    .frame(maxWidth:.infinity, alignment:.leading)
                Text(job.phase == .deferred ? "已顺延" : job.phase.rawValue).font(.subheadline.weight(.medium))
                    .foregroundStyle(job.phase == .deferred ? Color.accentColor : Color.secondary)
                    .fixedSize(horizontal:true, vertical:false)
            }
            Text(verbatim:details).font(.caption)
            if let usage = job.usage {
                Text(receipt(usage)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let reason = job.reason { Text(verbatim:reason).font(.footnote).foregroundStyle(.secondary) }
            if job.phase == .waiting {
                Button("取消排队",role:.cancel) {
                    Task { await StoryTaskScheduler.shared.cancelWaiting(id:job.id) }
                }
                .buttonStyle(.borderless)
                .frame(minHeight:44)
            }
        }
        .padding(.vertical,4)
    }

    private var details: String {
        let label = job.turn.map { $0 > 0 ? "第 \($0) 幕" : "开场" } ?? "本局"
        var parts = [label, job.automatic ? "自动" : "手动"]
        if job.purposes.count > 1 { parts.append("合并 \(job.purposes.count) 项") }
        parts.append(job.attempts == 0 ? "未发送" : "获准请求 \(job.attempts) 次")
        return parts.joined(separator:" · ")
    }

    private func receipt(_ usage: StoryTaskUsage) -> String {
        let fields: [String?] = [usage.inputTokens.map { "输入 \($0)" },
                                 usage.outputTokens.map { "输出 \($0)" },
                                 usage.totalTokens.map { "总计 \($0)" }]
        return (usage.isPartial ? "部分回执 · " : "") + fields.compactMap { $0 }.joined(separator:" · ") + " tokens"
    }
}
