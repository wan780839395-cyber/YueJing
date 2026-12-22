import ReaderDomain
import SwiftUI

struct StoryGenerationDetailsView: View {
    let draft: StoryGenerationDraft
    let appearance: LibraryAppearance
    @State private var showWorldBook = false
    @State private var showTools = false
    @State private var includeUnmatched = false

    private var operation: String {
        switch draft.generationType {
        case .normal: return "新消息"
        case .continue: return "续写上一条，保留原候选"
        case .regenerate: return "重新生成，保留原候选"
        case .swipe: return "生成新候选"
        case .quiet: return "场外提问，回复不入剧情"
        case .impersonate: return "拟写玩家消息，只生成草稿"
        }
    }

    private func omission(_ label: String, numbers: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption.weight(.medium))
            Text(numbers.map(String.init).joined(separator: "、"))
                .textSelection(.enabled)
                .foregroundStyle(appearance.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let budget = draft.contextReport
        let tools = draft.advertisedTools
        VStack(alignment: .leading, spacing: 12) {
            Text(operation).font(.subheadline.bold())
            LabeledContent("以谁的口吻", value: draft.generationType == .impersonate ? draft.speakingSession.playerName : draft.speakerName)
            if draft.speakerProfileID != nil {
                Label("使用该人物单独绑定的模型", systemImage: "person.crop.circle.badge.checkmark")
                    .foregroundStyle(appearance.accent)
            }
            Divider()
            HStack {
                Text("预计上下文用量").font(.subheadline.weight(.medium))
                Spacer()
                if let limit = budget.limit {
                    Text(budget.modelContextOverride ? "模型档案 \(limit)" : "预设 \(limit)").monospacedDigit()
                }
            }
            if let allowed = budget.availableInput {
                let input = min(budget.estimatedInput, allowed)
                if allowed > 0 {
                    ProgressView(value: Double(input), total: Double(allowed))
                        .tint(budget.exceedsEstimate ? appearance.sealAccent : appearance.accent)
                        .accessibilityLabel("输入已用 \(budget.estimatedInput)，可用 \(allowed)")
                }
                LabeledContent("输入 / 可用空间", value: "约 \(budget.estimatedInput) / \(allowed) tokens")
            } else {
                LabeledContent("输入（含工具定义）", value: "约 \(budget.estimatedInput) tokens")
            }
            if budget.responseReserved > 0 { LabeledContent("为回复预留", value: "\(budget.responseReserved) tokens") }
            if !budget.totals.isEmpty {
                DisclosureGroup("查看各类内容的用量") {
                    ForEach(budget.totals) { item in
                        LabeledContent(item.label, value: "约 \(item.tokens) tokens")
                    }
                }
            }
            if !budget.omittedSequences.isEmpty {
                DisclosureGroup("未带入完整对话的 \(budget.omittedSequences.count) 幕") {
                    if !budget.earlierThanWindow.isEmpty {
                        omission("超出最近幕数", numbers: budget.earlierThanWindow)
                    }
                    if !budget.trimmedToFit.isEmpty {
                        omission("为上下文腾出空间", numbers: budget.trimmedToFit)
                    }
                    Text("这些幕次的记忆和摘要仍可能作为资料参与。")
                        .foregroundStyle(appearance.secondary)
                }
            }
            if budget.exceedsEstimate {
                Label("保留本轮输入和必要资料后，预计仍超出窗口。可检查内容和回复预留量，或自行决定发送。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(appearance.sealAccent)
            }
            Text("本机按文字估算，模型的分词和实际计费可能不同。")
                .foregroundStyle(appearance.secondary).font(.caption)
            if !draft.quickReplyEffects.isEmpty {
                Divider()
                StoryGenerationQuickReplyDetails(effects: draft.quickReplyEffects)
            }
            if draft.requiresBrowserProcessing, let notice = draft.browserNotice {
                Label(notice, systemImage: "globe").foregroundStyle(appearance.secondary).font(.caption)
            }
            if let summary = draft.retrievalSummary {
                Text("历史检索 · " + summary).font(.caption).foregroundStyle(appearance.secondary)
            }
            if !draft.documentExcerpts.isEmpty {
                Divider()
                DisclosureGroup("资料库引用（\(draft.documentExcerpts.count)）") {
                    ForEach(draft.documentExcerpts) { part in
                        StoryDataBankExcerptView(excerpt: part).padding(.vertical, 5)
                    }
                }
            }
            if !draft.includedBookExcerpts.isEmpty || !draft.evidenceTurns.isEmpty {
                Divider()
                StoryEvidencePreview(draft: draft)
            }
            if !draft.worldBookEvidence.isEmpty {
                Divider()
                worldBook
            }
            if !tools.isEmpty {
                Divider()
                DisclosureGroup("模型可用的工具（\(tools.count)）", isExpanded: $showTools) {
                    if showTools {
                        ForEach(tools) { tool in
                            StoryToolTrialView(draft: draft, tool: tool)
                                .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .font(.footnote)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .accessibilityIdentifier("story.genConfirm.context")
    }

    private var worldBook: some View {
        let evidence = draft.worldBookEvidence
        let included = evidence.filter { $0.reason == .accepted }.count
        return DisclosureGroup("世界书入选 \(included) / \(evidence.count)", isExpanded: $showWorldBook) {
            if showWorldBook {
                Toggle("含未入选条目", isOn: $includeUnmatched).font(.footnote)
                ForEach(evidence.filter { includeUnmatched || $0.reason == .accepted }) { hit in
                    let index = hit.entryIndex
                    let title = draft.worldBookNames.indices.contains(index) ? draft.worldBookNames[index] : ""
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title.isEmpty ? "条目 \(index + 1)" : title).fontWeight(.medium)
                        Text(reason(hit)).font(.caption).foregroundStyle(appearance.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func reason(_ hit: StoryWorldBook.MatchEvidence) -> String {
        switch hit.reason {
        case .accepted: return "入选 · 第 \(hit.round) 轮 · 约 \(hit.estimatedTokens) tokens"
        case .disabled: return hit.disabledByPreset ? "当前预设已关闭对应世界书槽位" : "已关闭"
        case .noMatch: return "未命中"
        case .secondary: return "未满足组合条件"
        case .delay: return "尚未到启用时间"
        case .cooldown: return "仍在冷却"
        case .recursion: return "递归条件未满足"
        case .filter: return "不适用本次角色或生成方式"
        case .probability: return "本次概率判定未选中"
        case .group: return "同组其他条目入选"
        case .budget: return "超出世界书预算"
        case .invalidRegex: return "正则表达式无效"
        case .guarded: return "受剧透保护"
        }
    }
}

private struct StoryEvidencePreview: View {
    let draft: StoryGenerationDraft

    var body: some View {
        DisclosureGroup("核对原著与记忆出处") {
            VStack(alignment: .leading, spacing: 12) {
                Text("展开可以核对附近的原文。发送内容以本页下方的消息清单为准。")
                    .foregroundStyle(.secondary).font(.caption)
                ForEach(Array(draft.includedBookExcerpts.enumerated()), id: \.offset) { _, item in
                    if let location = item.source {
                        let prefix = location.spineIndex.map { "EPUB 第 \($0 + 1) 节" } ?? "TXT"
                        DisclosureGroup("\(item.spoilerGuard ? "活世界参考" : "原著") · \(prefix) · UTF-16 \(location.utf16Offset)") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("本次引用").font(.caption.bold())
                                StorySelectablePassage(title: "本次引用", text: item.text)
                                Text("本地上下文").font(.caption.bold())
                                StorySelectablePassage(title: "本地上下文", text: location.nearbyText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    } else {
                        StorySelectablePassage(title: "本次引用", text: item.text).textSelection(.enabled)
                    }
                }
                ForEach(draft.evidenceTurns.keys.sorted(), id: \.self) { number in
                    if let turn = draft.evidenceTurns[number] {
                        DisclosureGroup("第 \(number) 幕 · 记忆依据") {
                            VStack(alignment: .leading, spacing: 6) {
                                if let hit = draft.historyReferences.first(where: { $0.sequence == number }) {
                                    Text("本轮检索 · " + hit.origin.rawValue).font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: hit.excerpt)
                                }
                                ForEach(Array(draft.sceneBrief.entries.enumerated()), id: \.offset) { _, entry in
                                    if entry.sequence == number && entry.layer != .recentAction && entry.layer != .recentNarration {
                                        Text(entry.reason).font(.caption).foregroundStyle(.secondary)
                                        StorySelectablePassage(title: "记忆依据", text: entry.text)
                                    }
                                }
                                Divider()
                                if let user = turn.userText { StorySelectablePassage(title: "玩家行动", text: user).foregroundStyle(.secondary) }
                                if let reply = turn.assistantText { StorySelectablePassage(title: "本幕回复", text: reply) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    }
                }
            }.padding(.top, 6)
        }
        .accessibilityIdentifier("story.genConfirm.evidence")
    }
}

private struct StoryToolTrialView: View {
    let draft: StoryGenerationDraft
    let tool: StoryToolPreview
    @State private var arguments: String
    @State private var result: StoryToolTrial?
    @State private var running: Task<Void, Never>?
    @State private var failed = false

    init(draft: StoryGenerationDraft, tool: StoryToolPreview) {
        self.draft = draft
        self.tool = tool
        _arguments = State(initialValue: tool.sampleArguments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tool.id).font(.caption.monospaced().bold()).textSelection(.enabled)
            Text(tool.summary)
            DisclosureGroup("参数格式") {
                Text(tool.schema).font(.caption.monospaced()).textSelection(.enabled)
            }
            if tool.canSimulate {
                TextField("输入 JSON 参数", text: $arguments, axis: .vertical)
                    .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(running != nil)
                    .onChange(of: arguments) { _ in result = nil; failed = false }
                Button("用本局副本试跑") {
                    let input = arguments
                    running = Task { @MainActor in
                        defer { if !Task.isCancelled { running = nil } }
                        do {
                            let receipt = try await draft.simulateTool(tool.id, arguments: input)
                            guard !Task.isCancelled else { return }
                            result = receipt
                            failed = false
                        } catch {
                            guard !Task.isCancelled else { return }
                            result = nil
                            failed = true
                        }
                    }
                }.disabled(running != nil)
                if failed { Text("参数不符合要求，或目标条目不属于本局。").foregroundStyle(.secondary) }
                if let result {
                    Text(result.changes.isEmpty ? "只读，未修改数据" : "模拟改动，未保存").fontWeight(.medium)
                    Text((result.changes + [result.result]).joined(separator: "\n")).textSelection(.enabled)
                }
            } else {
                Text("仅预览声明。这里不会执行外部工具。").foregroundStyle(.secondary)
            }
        }
        .onDisappear { running?.cancel(); running = nil }
    }
}
