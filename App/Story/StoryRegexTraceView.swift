import Foundation
import ReaderDomain
import SwiftUI

private actor StoryRegexReplay {
    struct Result: Sendable {
        let input: String
        let output: String
        let steps: [StoryRegexPipeline.Trace]
    }

    func run(turn: StoryTurn, pipeline: StoryRegexPipeline, depth: Int, visibleMessageDepth: Int?, stage: StoryRegexPipeline.Stage,
             placement: StoryRegexPipeline.Placement, entireReply: Bool) -> Result {
        let raw = turn.assistantText ?? ""
        let input: String
        switch placement {
        case .action: input = turn.userText ?? ""
        case .reasoning: input = StoryThinkingExtractor.extract(from: raw).thinking ?? ""
        case .narration: input = stage == .display && !entireReply ? StoryThinkingExtractor.extract(from: raw).prose : raw
        case .worldInfo: input = ""
        }
        let result = pipeline.inspect(stage, to: input, placement: placement, depth: depth,
                                      visibleMessageDepth: visibleMessageDepth)
        return .init(input: input, output: result.text, steps: result.trace)
    }
}

/// A local replay against the saved text and the currently active pipeline. Never
/// present it as the wire response when source-edit rules already changed the turn.
@MainActor
struct StoryRegexTraceView: View {
    let turn: StoryTurn
    let pipeline: StoryRegexPipeline
    let depth: Int
    let appearance: LibraryAppearance
    let messageDepth: StoryRegexPipeline.MessageDepth?
    @Environment(\.dismiss) private var dismiss
    @State private var stage: StoryRegexPipeline.Stage = .display
    @State private var placement: StoryRegexPipeline.Placement
    @State private var entireReply = false
    @State private var replay: StoryRegexReplay.Result?

    init(turn: StoryTurn, pipeline: StoryRegexPipeline, depth: Int, appearance: LibraryAppearance,
         messageDepth: StoryRegexPipeline.MessageDepth? = nil) {
        self.turn = turn
        self.pipeline = pipeline
        self.depth = max(0, depth)
        self.appearance = appearance
        self.messageDepth = messageDepth
        _placement = State(initialValue: turn.assistantText == nil ? .action : .narration)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("第 \(turn.sequence) 幕 · 幕深度 \(depth)")
                        .font(.headline)
                    if let visibleMessageDepth {
                        Text("所选消息深度 \(visibleMessageDepth) · 按当前可见消息倒序计算")
                            .font(.caption).foregroundStyle(appearance.secondary)
                    } else if turn.isSystem {
                        Text("隐藏消息不计入历史深度，本次仅按幕深度试算。")
                            .font(.caption).foregroundStyle(appearance.secondary)
                    }
                    Text("按当前规则重放已保存的消息。正文显示会先分离思考。若写入时已替换文字，这里无法还原当时收到的原始回复。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                    Picker("执行阶段", selection: $stage) {
                        Text("显示").tag(StoryRegexPipeline.Stage.display)
                        Text("请求历史").tag(StoryRegexPipeline.Stage.promptHistory)
                        Text("模拟写入").tag(StoryRegexPipeline.Stage.source)
                    }
                    .pickerStyle(.segmented)
                    Picker("消息部分", selection: $placement) {
                        if turn.userText != nil { Text("玩家").tag(StoryRegexPipeline.Placement.action) }
                        if turn.assistantText != nil {
                            Text("回复").tag(StoryRegexPipeline.Placement.narration)
                            Text("思考").tag(StoryRegexPipeline.Placement.reasoning)
                        }
                    }
                    .pickerStyle(.segmented)
                    if stage == .display, placement == .narration, pipeline.hasDisplayPanelTemplates {
                        Toggle("用完整回复检查思考面板", isOn: $entireReply)
                        if entireReply {
                            Text("此处显示整条回复的替换过程，只预览文字。思考卡会单独提取与思考段对应的网页面板。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                        }
                    }
                    if let replay {
                        StoryRegexTraceResult(input: replay.input, output: replay.output, trace: replay.steps, appearance: appearance)
                            .id(selection)
                    } else {
                        ProgressView("正在本机试算")
                    }
                }
                .padding()
            }
            .foregroundStyle(appearance.foreground)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .navigationTitle("正则处理对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task(id: selection) {
                replay = nil
                let result = await StoryRegexReplay().run(turn: turn, pipeline: pipeline, depth: depth,
                                                          visibleMessageDepth: visibleMessageDepth,
                                                          stage: stage, placement: placement, entireReply: entireReply)
                if !Task.isCancelled { replay = result }
            }
        }
    }

    private var visibleMessageDepth: Int? {
        placement == .action ? messageDepth?.action : messageDepth?.narration
    }
    private var selection: String { "\(turn.id)-\(depth)-\(visibleMessageDepth ?? -1)-\(stage.rawValue)-\(placement.rawValue)-\(entireReply)" }
}

@MainActor
struct StoryRegexTraceResult: View {
    let input: String
    let output: String
    let trace: [StoryRegexPipeline.Trace]
    let appearance: LibraryAppearance
    @State private var onlyChanges = true

    var body: some View {
        let changed = trace.filter { $0.outcome == .replaced }
        let count = changed.reduce(0) { $0 + $1.changes.count }
        VStack(alignment: .leading, spacing: 12) {
            Text("共 \(trace.count) 条规则 · \(changed.count) 条改写 · \(count) 处变化")
                .font(.subheadline.weight(.semibold))
            DisclosureGroup("处理前全文") { fullText(input) }
            DisclosureGroup("处理后全文") { fullText(output) }
            Toggle("只看改写", isOn: $onlyChanges)
                .font(.subheadline)
            if trace.isEmpty {
                Text("此阶段没有规则。").font(.caption)
            } else if changed.isEmpty && onlyChanges {
                Text("没有发生改写。关闭“只看改写”可查看其他规则的状态。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(trace.indices, id: \.self) { index in
                    let step = trace[index]
                    if !onlyChanges || step.outcome == .replaced {
                        StoryRegexStepView(step: step, number: index + 1, appearance: appearance)
                    }
                }
            }
        }
        .accessibilityIdentifier("story.regex.trace")
    }

    private func fullText(_ value: String) -> some View {
        Text(value.isEmpty ? "（空）" : value)
            .font(.body)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }
}

@MainActor
private struct StoryRegexStepView: View {
    let step: StoryRegexPipeline.Trace
    let number: Int
    let appearance: LibraryAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(number). \(step.name.isEmpty ? "未命名规则" : step.name)")
                .font(.subheadline.weight(.semibold))
            Text("\(origin) · \(outcome)")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
            if let first = step.firstMatch, step.outcome == .unchanged {
                excerpt("命中", source: step.before, range: first, tint: appearance.accent)
            }
            if !step.changes.isEmpty {
                DisclosureGroup("定位 \(step.changes.count) 处改写") {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(step.changes.indices, id: \.self) { offset in
                            let change = step.changes[offset]
                            Text("第 \(offset + 1) 处")
                                .font(.caption.weight(.medium))
                            excerpt("改写前", source: step.before, range: change.before, tint: appearance.sealAccent)
                            excerpt("改写后", source: step.after, range: change.after, tint: appearance.accent)
                            Divider()
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline)
            }
        }
        .padding(12)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func excerpt(_ title: String, source: String, range: NSRange, tint: Color) -> some View {
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(title) · UTF-16 偏移 \(range.location) · 长度 \(range.length)")
                .font(.caption.monospacedDigit()).foregroundStyle(appearance.secondary)
            highlighted(source, range: range, tint: tint).font(.body).textSelection(.enabled)
        }
    }

    private func highlighted(_ source: String, range: NSRange, tint: Color) -> Text {
        let text = source as NSString
        guard range.location <= text.length, NSMaxRange(range) <= text.length else { return Text(source) }
        let match = range.length == 0 ? range : text.rangeOfComposedCharacterSequences(for: range)
        let breaks = CharacterSet(charactersIn: "。！？!?…\r\n.")
        let left = NSRange(location: 0, length: match.location)
        let right = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
        let prior = text.rangeOfCharacter(from: breaks, options: .backwards, range: left)
        let next = text.rangeOfCharacter(from: breaks, options: [], range: right)
        let start = prior.location == NSNotFound ? 0 : NSMaxRange(prior)
        let end = next.location == NSNotFound ? text.length : NSMaxRange(next)
        let before = text.substring(with: NSRange(location: start, length: match.location - start))
        let after = text.substring(with: NSRange(location: right.location, length: end - right.location))
        let segment = match.length == 0 ? "〔空〕" : text.substring(with: match)
        return Text(before) + Text(segment).bold().foregroundColor(tint) + Text(after)
    }

    private var origin: String {
        switch step.origin {
        case .native: "阅境"
        case .preset: "预设"
        case .card: "角色卡"
        }
    }

    private var outcome: String {
        switch step.outcome {
        case .disabled: "未启用"
        case .invalidPattern: "正则无效或无法编译"
        case .placement: "对象不匹配"
        case .depth: "消息深度不符"
        case .noMatch: "未命中"
        case .unchanged: "命中，结果相同"
        case .replaced: "已替换"
        }
    }
}
