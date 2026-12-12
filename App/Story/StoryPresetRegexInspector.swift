import SwiftUI
import ReaderDomain

private actor StoryPresetRegexPreview {
    struct Output: Sendable {
        let text: String
        let trace: [StoryRegexPipeline.Trace]
    }

    func evaluate(rules: [StoryRegexRule], stage: StoryRegexPipeline.Stage, placement: StoryRegexPipeline.Placement,
                  depth: Int, text: String) -> Output {
        let sample = StoryRegexPipeline.inspectPreset(rules, stage: stage, text: text, placement: placement, depth: max(0, depth))
        return Output(text: sample.text, trace: sample.trace)
    }
}

@MainActor
struct StoryPresetRegexInspector: View {
    let rules: [StoryRegexRule]
    let appearance: LibraryAppearance
    @State private var stage: StoryRegexPipeline.Stage = .display
    @State private var placement: StoryRegexPipeline.Placement = .narration
    @State private var depth = 0
    @State private var sample = ""
    @State private var output: StoryPresetRegexPreview.Output?
    @State private var task: Task<Void, Never>?

    var body: some View {
        DisclosureGroup("本地试跑正则") {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅试跑此预设可编译的启用规则，不带入会话变量或改写故事。")
                    .font(.caption).foregroundStyle(appearance.secondary)
                Picker("执行阶段", selection: $stage) {
                    Text("写入").tag(StoryRegexPipeline.Stage.source)
                    Text("请求历史").tag(StoryRegexPipeline.Stage.promptHistory)
                    Text("显示").tag(StoryRegexPipeline.Stage.display)
                }
                .pickerStyle(.segmented)
                Picker("作用对象", selection: $placement) {
                    Text("玩家").tag(StoryRegexPipeline.Placement.action)
                    Text("回复").tag(StoryRegexPipeline.Placement.narration)
                    Text("世界书").tag(StoryRegexPipeline.Placement.worldInfo)
                    Text("思考").tag(StoryRegexPipeline.Placement.reasoning)
                }
                LabeledContent("消息深度") {
                    TextField("0", value: $depth, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                TextField("输入一小段测试文本", text: $sample, axis: .vertical)
                    .lineLimit(3...)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Button("查看替换结果", action: inspect)
                    .disabled(task != nil)
                    .accessibilityIdentifier("story.preset.regex.preview")
                if task != nil { ProgressView() }
                if let output {
                    StoryRegexTraceResult(input: sample, output: output.text, trace: output.trace, appearance: appearance)
                }
            }
            .padding(.top, 10)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius))
        .onDisappear(perform: reset)
        .onChange(of: rules) { _ in reset() }
        .onChange(of: sample) { _ in reset() }
        .onChange(of: depth) { _ in reset() }
        .onChange(of: placement) { _ in reset() }
        .onChange(of: stage) { _ in reset() }
    }

    private func inspect() {
        guard task == nil else { return }
        task = Task {
            let result = await StoryPresetRegexPreview().evaluate(rules: rules, stage: stage, placement: placement,
                                                                  depth: depth, text: sample)
            guard !Task.isCancelled else { return }
            output = result
            task = nil
        }
    }

    private func reset() {
        task?.cancel()
        task = nil
        output = nil
    }
}
