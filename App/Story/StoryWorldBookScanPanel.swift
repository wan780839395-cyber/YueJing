import ReaderDomain
import SwiftUI

@MainActor
struct StoryWorldBookScanPanel: View {
    let appearance: LibraryAppearance
    let service: LibraryService
    let sessionID: UUID?
    let entries: [StoryWorldBookRecord]
    let groups: [String: String]

    @State private var action = ""
    @State private var budget: Int?
    @State private var generationType: StoryGenerationType = .normal
    @State private var result: StoryWorldBookTrial?
    @State private var task: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        DisclosureGroup("本地试扫世界书") {
            VStack(alignment: .leading, spacing: 12) {
                Text(sessionID == nil ? "仅检查通用全局条目和试填文本。按原卡绑定的条目请进入对应对话试扫。"
                     : "根据输入和群聊设置选择本次讲者，再结合玩家身份、可见消息和触发记录试算。代写玩家时不读取讲者专属条目。")
                    .font(.caption).foregroundStyle(appearance.secondary)
                if generationType == .continue {
                    Text("继续会保留最后一条回复，不加新的玩家输入。").font(.caption)
                } else {
                    TextField(generationType == .regenerate || generationType == .swipe ? "留空沿用最后一幕的玩家输入" : "模拟当前输入，可留空",
                              text: $action, axis: .vertical).textFieldStyle(.roundedBorder)
                }
                Picker("生成类型", selection: $generationType) {
                    Text("普通").tag(StoryGenerationType.normal)
                    Text("继续").tag(StoryGenerationType.continue)
                    Text("重写").tag(StoryGenerationType.regenerate)
                    Text("切换回复").tag(StoryGenerationType.swipe)
                    Text("代写玩家").tag(StoryGenerationType.impersonate)
                    Text("后台").tag(StoryGenerationType.quiet)
                }
                LabeledContent("世界书预算") {
                    TextField("留空跟随模型与预设", value: $budget, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                Button(action: scan) { Label("查看命中原因", systemImage: "text.magnifyingglass") }
                    .disabled(task != nil)
                    .accessibilityIdentifier("story.worldBook.scan")
                if task != nil { ProgressView() }
                if let errorMessage { Text(errorMessage).foregroundStyle(appearance.sealAccent) }
                if let result { evidence(result) }
                Text("仅在本机试算，包含你开启的生成前及世界书快捷回复。不会写进度、发请求或运行网页插件。网页改写、随机选择和实际预算可能改变结果。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
            .padding(.top, 10)
        }
        .font(.subheadline)
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14))
        .tint(appearance.accent)
        .onChange(of: entries) { _ in reset() }
        .onChange(of: action) { _ in reset() }
        .onChange(of: generationType) { _ in reset() }
        .onChange(of: budget) { _ in reset() }
        .onDisappear(perform: reset)
    }

    private func evidence(_ trial: StoryWorldBookTrial) -> some View {
        let rows = trial.evidence
        let records = Dictionary(trial.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accepted = rows.filter { $0.reason == .accepted }
        return LazyVStack(alignment: .leading, spacing: 8) {
            if let name = trial.speakerName {
                LabeledContent("本轮身份", value: name).font(.caption)
                LabeledContent("生效预设", value: trial.presetName ?? "未使用").font(.caption)
            }
            if let tokens = trial.resolvedTokenBudget {
                LabeledContent("本次预算", value: "\(tokens) tokens").font(.caption)
            }
            if trial.reusesInput { Text("沿用最后一幕的玩家输入").font(.caption) }
            if !trial.quickReplyEffects.isEmpty || (!trial.reusesInput && trial.scannedInput != action && generationType != .continue) {
                Text("试扫输入").font(.caption.weight(.medium))
                Text(trial.scannedInput.isEmpty ? "本轮无玩家行" : trial.scannedInput)
                    .font(.caption).textSelection(.enabled)
                ForEach(trial.quickReplyEffects) { effect in
                    Text("\(effect.event) · \(effect.title) · \(effect.skipped ?? "仅试算")")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
            }
            if trial.usesTurnPrefix {
                Text("按最后一幕之前的消息和本局快照试扫。全局条目沿用当前设置。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
            Text("纳入 \(accepted.count) / \(rows.count) 项")
                .font(.subheadline.weight(.medium))
            ForEach(rows) { row in
                let record = row.recordID.flatMap { records[$0] }
                let title = record.map(StoryWorldBookSource.title) ?? ""
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.isEmpty ? "条目 \(row.entryIndex + 1)" : title)
                        .lineLimit(2)
                    Text(reason(row))
                        .font(.caption)
                        .foregroundStyle(row.reason == .accepted ? appearance.accent : appearance.secondary)
                    StoryWorldBookMatchDetails(row: row, record: record, records: records, groups: groups, appearance: appearance)
                    Divider().padding(.vertical, 4)
                }
            }
        }
    }

    private func reason(_ row: StoryWorldBook.MatchEvidence) -> String {
        switch row.reason {
        case .accepted:
            let source = row.round == 0 ? "直接纳入" : "递归第 \(row.round) 轮"
            let keys = row.matchedKeyIndices.map { String($0 + 1) }.joined(separator: "、")
            return source + (keys.isEmpty ? "" : " · 主词 \(keys)") + " · 约 \(row.estimatedTokens) token"
        case .disabled:
            if row.outsideOwner { return "当前讲者或玩家身份不适用" }
            return row.disabledByPreset ? "当前预设已关闭对应世界书槽位" : "已停用"
        case .noMatch: return "主词未命中"
        case .secondary: return "辅助词条件不符"
        case .delay: return "尚未达到延迟要求"
        case .cooldown: return "冷却中"
        case .recursion: return "尚未进入对应递归层级"
        case .filter: return "角色或生成类型不符"
        case .probability: return "本次概率未通过"
        case .group: return "同组其他条目优先"
        case .budget: return "预算不足 · 约 \(row.estimatedTokens) token"
        case .invalidRegex: return "正则关键词无效"
        case .guarded: return "防剧透保护，未作普通注入"
        }
    }

    private func scan() {
        reset()
        task = Task {
            do {
                let preview = try await service.storyWorldBookTrial(sessionID: sessionID, action: action,
                    generationType: generationType, tokenBudget: budget, useModelDefaults: true,
                    quickReplies: StoryQuickActionSettings.loadAll())
                guard !Task.isCancelled else { return }
                result = preview
            } catch StoryGenerationError.unheardReply {
                guard !Task.isCancelled else { return }
                errorMessage = "这位角色没有亲历上一条回复，请改为普通发言或调整知情范围。"
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "无法读取当前世界书或消息，请刷新后重试。"
            }
            task = nil
        }
    }

    private func reset() {
        task?.cancel()
        task = nil
        result = nil
        errorMessage = nil
    }
}
