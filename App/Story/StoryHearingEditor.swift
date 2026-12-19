import ReaderDomain
import SwiftUI

@MainActor
struct StoryHearingEditor: View {
    let service: LibraryService
    let session: StorySession
    let routeActive: Bool
    let onSaved: ([StoryTurn]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var original: StoryHearingPlan?
    @State private var draft: StoryHearingPlan?
    @State private var memberID: UUID?
    @State private var query = ""
    @State private var focusIndex: Int?
    @State private var rangeStart: Int?
    @State private var pending: ClosedRange<Int>?
    @State private var errorText: String?
    @State private var saveIssue: String?
    @State private var confirmReset = false
    @State private var reloadID = UUID()
    @State private var saveTask: Task<Void, Never>?

    init(service: LibraryService, session: StorySession, routeActive: Bool,
         onSaved: @escaping ([StoryTurn]) -> Void) {
        self.service = service
        self.session = session
        self.routeActive = routeActive
        self.onSaved = onSaved
    }

    private enum Choice: String, CaseIterable {
        case direct = "亲耳听到"
        case absent = "未听到"
        case report = "只知转述"

        init(_ value: StoryHearing) {
            switch value {
            case .direct: self = .direct
            case .absent: self = .absent
            case .report: self = .report
            }
        }

        func value(keeping old: StoryHearing) -> StoryHearing {
            switch self {
            case .direct: return .direct
            case .absent: return .absent
            case .report:
                if case .report = old { return old }
                return .report("")
            }
        }
    }

    private var canSave: Bool {
        guard let draft, routeActive, saveTask == nil else { return false }
        return draft.hasChanges && !draft.hasEmptyReports
    }

    var body: some View {
        NavigationStack {
            Group {
                if let draft {
                    editor(draft)
                        .storyAutoToolSurface()
                } else if let errorText {
                    VStack(spacing: 14) {
                        Text(errorText).foregroundStyle(.secondary)
                        Button("重新读取") { reloadID = UUID() }
                    }.padding()
                } else {
                    ProgressView("正在读取人物和消息…")
                }
            }
            .disabled(saveTask != nil || !routeActive)
            .navigationTitle("角色知情范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saveTask != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTask == nil ? "保存" : "保存中…") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("story.hearing.save")
                }
            }
        }
        .storyAutoSheetChrome()
        .task(id: reloadID) { await load() }
        .alert("未保存知情范围", isPresented: Binding(
            get: { saveIssue != nil }, set: { if !$0 { saveIssue = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: { Text(saveIssue ?? "") }
        .interactiveDismissDisabled(saveTask != nil || draft?.hasChanges == true)
        .onChange(of: routeActive) { active in if !active { saveTask?.cancel() } }
        .onDisappear { saveTask?.cancel() }
    }

    private func editor(_ plan: StoryHearingPlan) -> some View {
        List {
            Section {
                if plan.members.isEmpty {
                    Text("请先在「玩家与群聊角色」中添加角色。")
                } else if let memberID {
                    Picker("谁知道这些事", selection: Binding(get: { memberID }, set: { id in selectMember(id) })) {
                        ForEach(Array(plan.members.enumerated()), id: \.element.id) { index, person in
                            Text("\(index + 1) · \(person.card.promptName)\(person.isPresent ? "" : "（离场）")")
                                .tag(person.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("story.hearing.member")
                    Text("保存后仅调整此角色生成时看到的历史，原文保留。可让角色忘记自己说过的话，也可只提供一段转述。")
                        .font(.footnote)
                    if plan.hasChanges {
                        Button("撤销本次所有角色的修改") { confirmReset = true }
                            .confirmationDialog("撤销所有角色尚未保存的修改？", isPresented: $confirmReset, titleVisibility: .visible) {
                                Button("撤销本次修改", role: .destructive) {
                                    draft = original
                                    selectMember(memberID)
                                }
                                Button("取消", role: .cancel) {}
                            }
                    }
                }
            } header: {
                Text("本局角色")
            } footer: {
                Text("转述会随这个角色的生成请求发给模型。玩家、旁白和全局摘要仍可读取原文。角色只听到部分对话时，自动总摘要需要单独配置摘要模型。手填设定、共享插件数据和其他消息也可能提到同一件事。请勿把这项设置用作保密或删除。")
            }
            if let memberID, !plan.members.isEmpty {
                history(plan, for: memberID).id(memberID)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if plan.hasEmptyReports { missingReport(plan) }
        }
        .searchable(text: $query, prompt: "搜索作者、原文或幕序号")
        .onChange(of: query) { text in if !text.isEmpty { focusIndex = nil } }
        .confirmationDialog("设置连续消息", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { range in
            Button("全部亲耳听到") { apply(.direct, to: range) }
            Button("全部未听到") { apply(.absent, to: range) }
            Button("逐条填写转述") { apply(.report, to: range) }
            Button("恢复这段原来的设置") { apply(nil, to: range) }
            Button("取消", role: .cancel) {}
        } message: { range in
            Text("从第 \(range.lowerBound + 1) 条到第 \(range.upperBound + 1) 条，共 \(range.count) 条。包含搜索结果中未显示的中间消息。仅更改当前选中的角色，保存后生效。")
        }
    }

    private func history(_ plan: StoryHearingPlan, for member: UUID) -> some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let indices = plan.lines.indices.filter { index in
            if let focusIndex { return focusIndex == index }
            if search.isEmpty { return true }
            let line = plan.lines[index]
            return line.author.localizedCaseInsensitiveContains(search)
                || line.text.localizedCaseInsensitiveContains(search)
                || String(line.turn.sequence) == search
        }
        return Section {
            if focusIndex != nil {
                Button("返回全部消息") { focusIndex = nil }
            }
            if let rangeStart {
                Button("已选第 \(rangeStart + 1) 条为起点，点此取消") { self.rangeStart = nil }
            }
            if indices.isEmpty {
                Text(plan.lines.isEmpty ? "还没有可设置的对话。" : "没有匹配的消息。").foregroundStyle(.secondary)
            }
            ForEach(indices, id: \.self) { index in
                let line = plan.lines[index]
                message(line, index: index, member: member, hearing: plan.hearing(for: member, at: line))
            }
        } header: {
            Text("当前对话 · \(indices.count) / \(plan.lines.count) 条")
        } footer: {
            Text("只显示当前版本的可见消息，不含开场。重抽时同一条玩家发言沿用原设置，新回复单独设置。选起点后再选终点，可修改或恢复连续多条。")
        }
    }

    private func message(_ line: StoryHearingPlan.Line, index: Int, member: UUID, hearing: StoryHearing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("第 \(index + 1) 条 · 第 \(line.turn.sequence) 幕 · \(line.isUser ? "玩家" : "回复") · \(line.author)")
                .font(.caption).foregroundStyle(.secondary)
            StorySelectablePassage(title: "第 \(line.turn.sequence) 幕 · \(line.author)", text: line.text)
            Picker("知情方式", selection: Binding(
                get: { Choice(draft?.hearing(for: member, at: line) ?? hearing) },
                set: { draft?.setHearing($0.value(keeping: hearing), for: member, at: line) }
            )) {
                ForEach(Choice.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("story.hearing.mode.\(index)")
            if case .report(let report) = hearing {
                TextField("此角色听到的转述", text: Binding(
                    get: {
                        if let value = draft?.hearing(for: member, at: line), case .report(let current) = value {
                            return current
                        }
                        return report
                    },
                    set: { draft?.setHearing(.report($0), for: member, at: line) }
                ), axis: .vertical)
                .lineLimit(2...)
                .accessibilityIdentifier("story.hearing.report.\(index)")
                if report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("请填写转述，或改选其他方式。").font(.footnote).foregroundStyle(.red)
                }
            }
            HStack {
                Button(rangeStart == nil ? "选作起点" : (rangeStart == index ? "取消起点" : "选作终点")) {
                    if let start = rangeStart {
                        if start == index { rangeStart = nil }
                        else { pending = min(start, index)...max(start, index) }
                    } else { rangeStart = index }
                }
                Spacer()
                if let previous = original?.hearing(for: member, at: line), previous != hearing {
                    Button("撤销此条修改") { draft?.setHearing(previous, for: member, at: line) }
                }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func missingReport(_ plan: StoryHearingPlan) -> some View {
        if let missing = firstMissing(in: plan) {
            Button("补写转述 · \(missing.person.card.promptName) · 第 \(missing.index + 1) 条") {
                selectMember(missing.person.id)
                query = ""
                focusIndex = missing.index
            }
            .accessibilityIdentifier("story.hearing.missing")
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    private func firstMissing(in plan: StoryHearingPlan) -> (person: StoryCastMember, index: Int)? {
        for member in plan.members {
            for (index, line) in plan.lines.enumerated() {
                if case .report(let text) = plan.hearing(for: member.id, at: line),
                   text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (member, index) }
            }
        }
        return nil
    }

    private func selectMember(_ id: UUID) {
        memberID = id
        rangeStart = nil
        pending = nil
        focusIndex = nil
    }

    private func apply(_ choice: Choice?, to range: ClosedRange<Int>) {
        guard let memberID, let original, var next = draft,
              next.lines.indices.contains(range.lowerBound), next.lines.indices.contains(range.upperBound) else { return }
        for index in range {
            let line = next.lines[index]
            let previous = next.hearing(for: memberID, at: line)
            let value = choice?.value(keeping: previous) ?? original.hearing(for: memberID, at: line)
            next.setHearing(value, for: memberID, at: line)
        }
        draft = next
        rangeStart = nil
        pending = nil
        query = ""
        focusIndex = nil
    }

    private func load() async {
        guard draft == nil, routeActive else { return }
        errorText = nil
        do {
            let plan = try await service.storyHearingPlan(for: session)
            guard !Task.isCancelled, routeActive, plan.session.id == session.id else { return }
            let current = plan.members.first { $0.id == session.speakerID }
            memberID = (current ?? plan.members.first)?.id
            original = plan
            draft = plan
        } catch {
            if !Task.isCancelled { errorText = "未能读取本局人物与消息，请稍后重试。" }
        }
    }

    private func save() {
        guard canSave, let draft else { return }
        saveIssue = nil
        saveTask = Task { @MainActor in
            defer { saveTask = nil }
            do {
                let turns = try await service.saveStoryHearing(draft)
                guard !Task.isCancelled, routeActive, session.id == draft.session.id else { return }
                onSaved(turns)
                dismiss()
            } catch StoryTurnError.staleCount {
                if !Task.isCancelled { saveIssue = "对话或人物已经变化，请关闭后重新打开核对。" }
            } catch {
                if !Task.isCancelled { saveIssue = "请确认转述均已填写，等当前生成结束后再试。" }
            }
        }
    }
}
