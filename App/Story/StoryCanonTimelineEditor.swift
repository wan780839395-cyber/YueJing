import ReaderDomain
import SwiftUI

struct StoryCanonTimelineEditor: View {
    let session: StorySession
    @Environment(\.dismiss) private var dismiss
    @State private var draft: StoryDivergenceProfile
    @State private var causes: String
    @State private var forbidden: String
    @State private var horizon: StoryCanonHorizonState
    @State private var scope: StoryReferenceScope
    @State private var excerptCount: String
    @State private var agency: StoryPlayerAgency
    @State private var problem: String?
    private let original: StoryDivergenceProfile

    init(session: StorySession) {
        self.session = session
        let initial = StoryDivergenceStore.load(sessionID: session.id)
        original = initial
        let settings = initial.references ?? .init()
        _scope = State(initialValue: settings.scope)
        _excerptCount = State(initialValue: settings.excerptCount.map(String.init) ?? "")
        _agency = State(initialValue: initial.agency ?? .inherit)
        _draft = State(initialValue: initial)
        _causes = State(initialValue: initial.alteredCauses.joined(separator: "\n"))
        _forbidden = State(initialValue: initial.activeForbiddenEvents.joined(separator: "\n"))
        _horizon = State(initialValue: initial.effectiveHorizon)
    }

    private var prepared: StoryDivergenceProfile {
        var next = draft
        next.agency = agency == .inherit ? nil : agency
        if !session.isStandalone {
            next.references = .init(scope: scope, excerptCount: Int(excerptCount))
            if original.horizon != nil || horizon != StoryCanonHorizonState() {
                next.horizon = horizon
            } else {
                next.horizon = nil
            }
        }
        next.alteredCauses = causes.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let blocked = forbidden.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        next.forbiddenEvents = blocked.isEmpty ? nil : blocked
        return next
    }

    var body: some View {
        StoryAutoAppearanceReader { appearance in
            NavigationStack {
                Form {
                    Section {
                        Text("只修改本分支。你可以记下已经改变的条件，也可以安排尚未发生的事件。原书和其他分支保持原样。")
                        if session.isPureTavern {
                            Label("当前使用纯酒馆模式。内容仅保存在本机，切到阅境增强后才会加入提示。", systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        if let problem { Text(problem).foregroundStyle(.red) }
                    }
                    .font(.footnote)
                    .listRowBackground(appearance.surface)
                    Section {
                        Picker("角色自主权", selection: $agency) {
                            ForEach(StoryPlayerAgency.allCases, id: \.self) { option in Text(option.title).tag(option) }
                        }
                        if !session.isStandalone {
                            Picker("原著参考", selection: $scope) {
                                ForEach(StoryReferenceScope.allCases, id: \.self) { option in Text(option.title).tag(option) }
                            }
                            if scope != .openingOnly {
                                LabeledContent("匹配片段数") {
                                    TextField("不限", text: $excerptCount).keyboardType(.numberPad)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                        }
                    } header: {
                        Text("演绎方式")
                    } footer: {
                        if !session.isStandalone {
                            Text("已读范围止于保存的阅读位置。没有可靠进度时不会额外认定已读内容。受保护的未读片段在阅境增强模式下会作为保密资料发送给模型（纯酒馆模式不注入）。选「只检索已读范围」可排除它们，选「允许参考全书」可让主模型直接使用全书精选原句。数量留空时检索所有命中，可能增加延迟和上下文用量。")
                        }
                    }
                    .listRowBackground(appearance.surface)
                    if !session.isStandalone {
                        Section {
                            Picker("原著风向节奏", selection: $horizon.pace) {
                                ForEach(StoryCanonHorizonPace.allCases, id: \.self) { pace in
                                    Text(pace.title).tag(pace)
                                }
                            }
                            Text(horizon.pace.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if horizon.pace != .silent {
                                LabeledContent("当前风向位置") {
                                    Text(horizon.lastChapterTitle.isEmpty
                                         ? "第 \(horizon.segmentIndex + 1) 段"
                                         : "\(horizon.lastChapterTitle) · 第 \(horizon.segmentIndex + 1) 段")
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 12) {
                                    Button {
                                        horizon.segmentIndex = max(0, horizon.segmentIndex - 1)
                                        horizon.turnsWithoutCanonTouch = 0
                                    } label: {
                                        Label("回退一段", systemImage: "backward.frame")
                                            .frame(maxWidth: .infinity, minHeight: 36)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(horizon.segmentIndex == 0)
                                    Button {
                                        horizon.segmentIndex += 1
                                        horizon.turnsWithoutCanonTouch = 0
                                    } label: {
                                        Label("推进一段", systemImage: "forward.frame")
                                            .frame(maxWidth: .infinity, minHeight: 36)
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Toggle("暂停自动推进", isOn: $horizon.paused)
                            }
                        } header: {
                            Text("原著沙盒风向")
                        } footer: {
                            Text("风向窗按原文直读切片，不催促主线，只在改写因果、转场或长久未触及原著时动态滑动。原著主角或关键前提若被你改写，依赖旧前提的桥段会自动剥离失效。")
                        }
                        .listRowBackground(appearance.surface)
                    }
                    Section("已经改变的因果") {
                        TextField("每行记录一处改变", text: $causes, axis: .vertical)
                            .lineLimit(3...)
                        LabeledContent("分歧度") {
                            TextField("数值", value: $draft.level, format: .number)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                    .listRowBackground(appearance.surface)
                    Section {
                        TextField("每行一条本局禁止发生的原著桥段或事件", text: $forbidden, axis: .vertical)
                            .lineLimit(2...)
                    } header: {
                        Text("本局禁演清单")
                    } footer: {
                        Text("写入清单的桥段会被最高优先级屏蔽，严禁触发或回退到这些原著情节。")
                    }
                    .listRowBackground(appearance.surface)
                    events.listRowBackground(appearance.surface)
                    plans.listRowBackground(appearance.surface)
                    Section("将加入阅境增强的内容") {
                        let preview = StoryCanonTimeline.buildPromptBlock(from: prepared)
                        Text(preview.isEmpty ? "没有待注入的内容" : preview)
                            .font(.footnote).textSelection(.enabled)
                    }
                    .listRowBackground(appearance.surface)
                }
                .storyToolSurface(appearance)
                .navigationTitle("分歧与后续事件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }
                }
            }
            .storySheetChrome(appearance)
        }
    }

    private var events: some View {
        Section {
            ForEach($draft.pendingCanonEvents) { $event in
                VStack(alignment: .leading) {
                    TextField("章节或时点", text: $event.chapterTitle)
                    TextField("可能发生什么", text: $event.summary, axis: .vertical)
                    Picker("事件状态", selection: $event.status) {
                        Text("待发生").tag(StoryCanonEventStatus.pending)
                        Text("已发生").tag(StoryCanonEventStatus.triggered)
                        Text("已改写").tag(StoryCanonEventStatus.altered)
                        Text("已失效").tag(StoryCanonEventStatus.invalidated)
                    }
                    .pickerStyle(.segmented)
                    TextField("前提、改写原因或后续影响", text: $event.note, axis: .vertical)
                        .font(.subheadline)
                }
            }.onDelete { draft.pendingCanonEvents.remove(atOffsets: $0) }
            Button("增加一个事件") {
                draft.pendingCanonEvents.append(.init(chapterTitle: "", summary: ""))
            }
        } header: {
            Text("事件")
        } footer: {
            Text("已发生的事件不会反复被当成将来。标为已改写后，后续推演优先参考新的因果。左滑可移除。")
        }
    }

    private var plans: some View {
        Section {
            ForEach($draft.offstageThreads) { $plan in
                VStack(alignment: .leading) {
                    TextField("谁在行动", text: $plan.actorName)
                    TextField("想做什么", text: $plan.goal, axis: .vertical)
                    TextField("已经发生了什么", text: $plan.progress, axis: .vertical)
                    TextField("消息可能如何传来", text: $plan.revealThrough, axis: .vertical)
                    Toggle("结束这条线索", isOn: $plan.resolved)
                }
            }.onDelete { draft.offstageThreads.remove(atOffsets: $0) }
            Button { draft.offstageThreads.append(.init()) } label: {
                Label("添加场外人物", systemImage: "person.badge.plus")
            }
        } header: {
            Text("场外行动")
        } footer: {
            Text("目标和进展分开记录。尚未结束的线索会随下次剧情请求交给模型推演。不会在后台自行发请求。")
        }
    }

    private func save() {
        let next = prepared
        if !session.isStandalone, scope != .openingOnly, !excerptCount.isEmpty, (Int(excerptCount) ?? 0) < 1 {
            problem = "匹配片段数请填正整数，或留空。"
            return
        }
        func blank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !next.pendingCanonEvents.contains(where: { blank($0.summary) }) else {
            problem = "请补上事件概要，或左滑移除空白项。"
            return
        }
        guard !next.offstageThreads.contains(where: { blank($0.actorName) || blank($0.goal) }) else {
            problem = "请写明场外人物和目标，或左滑移除空白项。"
            return
        }
        guard StoryDivergenceStore.load(sessionID: session.id) == original else {
            problem = "分支记录已变化，请先重新打开核对。"
            return
        }
        StoryDivergenceStore.save(next, sessionID: session.id)
        guard StoryDivergenceStore.load(sessionID: session.id) == next else {
            problem = "保存失败。改动仍保留在当前页面。"
            return
        }
        dismiss()
    }
}

struct StoryBranchComparisonView: View {
    let service: LibraryService
    let session: StorySession
    @State private var comparison: StoryBranchComparison?
    @State private var failed = false
    @State private var selectedSequence: Int?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        NavigationStack {
            Group {
                if let comparison {
                    contents(comparison)
                        .storyAutoToolSurface()
                }
                else if failed { Text("无法读取分支记录。").foregroundStyle(.secondary) }
                else { ProgressView("读取两条时间线…") }
            }
            .navigationTitle("对照分支")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task(id: session.id) {
                do {
                    let result = try await service.store.storyBranchComparison(sessionID: session.id)
                    try Task.checkCancellation()
                    comparison = result
                    selectedSequence = result.firstDifference
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
        .storyAutoSheetChrome()
    }

    private func contents(_ result: StoryBranchComparison) -> some View {
        List {
            Section {
                Text(result.forkSequence == 0 ? "从开场分叉" : "从第 \(result.forkSequence) 幕之后分叉").bold()
                if result.parent == nil {
                    Text("原分支已移除。当前分支仍能独立使用。")
                } else if let first = result.firstDifference {
                    Text("正文最早在第 \(first) 幕不同。")
                } else {
                    Text("两边的发言人与正文相同。")
                }
            }
            if let parent = result.parent {
                Section("仅一边存在或内容不同的记录") {
                    paired {
                        detailTitle(parent, title: "原分支")
                        detailTitle(result.branch, title: "当前分支")
                    }
                    // One list row per comparison. Avoid laying out an entire
                    // branch's memories and cards as one very tall cell.
                    let count = max(parent.uniqueDetails.count, result.branch.uniqueDetails.count)
                    ForEach(0..<count, id: \.self) { index in
                        paired {
                            detail(parent, at: index, title: "原分支")
                            detail(result.branch, at: index, title: "当前分支")
                        }
                    }
                }
                let total = max(result.branch.turns.count, parent.turns.count)
                if total > 0 {
                    Section("逐幕核对") {
                        let selected = selectedSequence ?? max(1, min(total, result.forkSequence))
                        Stepper("第 \(selected) 幕", value: Binding(get: { selected }, set: { selectedSequence = $0 }), in: 1...total)
                        paired {
                            message(parent, sequence: selected, title: "原分支")
                            message(result.branch, sequence: selected, title: "当前分支")
                        }
                    }
                }
            } else {
                Section("当前分支") {
                    detailTitle(result.branch, title: result.branch.title)
                    ForEach(result.branch.uniqueDetails.indices, id: \.self) { index in
                        detail(result.branch, at: index, title: "当前分支")
                    }
                }
            }
        }
    }

    @ViewBuilder private func paired<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if size.isAccessibilitySize { VStack(alignment: .leading, spacing: 20, content: content) }
        else { HStack(alignment: .top, spacing: 16, content: content) }
    }

    private func detailTitle(_ side: StoryBranchComparison.Side, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text("\(side.player) · \(side.turns.count) 幕").font(.caption).foregroundStyle(.secondary)
            if side.uniqueDetails.isEmpty { Text("无独有记录").font(.footnote) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func detail(_ side: StoryBranchComparison.Side, at index: Int, title: String) -> some View {
        if side.uniqueDetails.indices.contains(index) {
            let item = side.uniqueDetails[index]
            VStack(alignment: .leading, spacing: 4) {
                StorySelectablePassage(title: title + "记录名称", text: title + " · " + item.label)
                    .font(.caption.bold()).foregroundStyle(.secondary)
                StorySelectablePassage(title: title + "记录", text: item.text).font(.footnote)
                if let evidence = item.evidence {
                    StorySelectablePassage(title: title + "原文依据", text: "“\(evidence)”")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let seq = item.sequence, seq > 0, seq <= side.turns.count {
                    Button("查看第 \(seq) 幕") { selectedSequence = seq }
                        .buttonStyle(.borderless).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !size.isAccessibilitySize {
            Color.clear.frame(maxWidth: .infinity).frame(height: 1).accessibilityHidden(true)
        }
    }

    private func message(_ side: StoryBranchComparison.Side, sequence: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let turn = side.turns.first(where: { $0.sequence == sequence }) {
                if let text = turn.userText {
                    Text(turn.playerName ?? side.player).font(.caption.bold())
                    StorySelectablePassage(title: title + " · 第 \(sequence) 幕", text: text).font(.footnote)
                }
                if let text = turn.assistantText {
                    Text(turn.isSystem ? "本地注释" : (turn.speakerName ?? "叙述")).font(.caption.bold())
                    StorySelectablePassage(title: title + " · 第 \(sequence) 幕", text: text).font(.footnote)
                }
            } else { Text("尚未发生").foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
