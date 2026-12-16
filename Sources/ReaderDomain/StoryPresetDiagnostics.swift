import Foundation

public struct StoryPresetDiagnosticItem: Identifiable, Equatable, Sendable {
    public enum Category: String, Equatable, Sendable { case innerThought, thinkingCoT, actionChoices, frontendHTML, regexPipeline }
    public enum Severity: String, Equatable, Sendable { case ok, attention, inactive }
    public let id: String
    public let category: Category
    public let title: String
    public let severity: Severity
    public let summary: String
    public let matchedRuleNames: [String]
}

public struct StoryPresetSamplePreview: Equatable, Sendable {
    public let rawSample: String
    public let extractedThinking: String?
    public let displayProse: String
    public let extractedChoices: [String]
    public let extractedTips: String?
    public let hasInnerThoughtSpans: Bool
    public let hasFrontendHTMLBlock: Bool
}

public struct StoryPresetCompatibilityReport: Equatable, Sendable {
    public let items: [StoryPresetDiagnosticItem]
    public let samplePreview: StoryPresetSamplePreview
}

public enum StoryPresetDiagnostics: Sendable {
    private static let thinking = "<thinking>让那封未拆的信留在灯下。</thinking>"
    private static let choices = """
    <small>请选择下一步行动：
    1️⃣ 拆开信封
    2️⃣ 听听门外的脚步
    3️⃣ 吹灭灯火
    4️⃣ 将信收起
    tips: 雨声渐近。</small>
    """

    public static func diagnose(_ version: StoryPresetVersion, blockRenderEnabled: Bool = true,
                                interactiveBridgeEnabled: Bool = true) -> StoryPresetCompatibilityReport {
        let entries = version.entries.filter(\.enabled).map { ($0.name + "\n" + $0.content).lowercased() }
        func mentions(_ markers: [String]) -> Bool {
            entries.contains { entry in markers.contains(where: entry.contains) }
        }
        func html(_ text: String) -> Bool {
            text.range(of: #"(?i)(?<![a-z0-9_])html(?![a-z0-9_])"#, options: .regularExpression) != nil ||
                ["<!doctype", "<script", "<div", "<section", "<style", "<button", "<svg", "<table"].contains(where: text.lowercased().contains) || interactive(text)
        }
        func interactive(_ text: String) -> Bool {
            text.range(of: #"(?i)(?<![a-z0-9_])js(?![a-z0-9_])"#, options: .regularExpression) != nil ||
                ["<script", "onclick", "stscript", "javascript", "triggerslash"].contains(where: text.lowercased().contains)
        }
        let rules = version.activePresetRegexRules
        var cleaners: [String] = [], removers: [String] = [], cards: [String] = [], frontend: [String] = [], suspicious: [String] = []
        var thoughtTemplates: [String] = []
        var usesBridge = entries.contains(where: interactive)
        for rule in rules where rule.enabled && rule.explicitEmptyPlacement != true {
            let one = StoryRegexPipeline().addingPresetRules([rule])
            if one.rules.isEmpty || one.rules.contains(where: { $0.pattern.firstMatch(in: "", range: NSRange(location: 0, length: 0)) != nil }) {
                suspicious.append(rule.name)
            }
            let display = one.rules.contains { $0.stage == .display } && (rule.placement.isEmpty || rule.placement.contains(2))
            if display {
                if one.hasDisplayPanelTemplates, rule.pattern.range(of: #"(?i)\b(?:think|thinking|thought_process|think_nya|report_nya)\b"#,
                                                                    options: .regularExpression) != nil {
                    thoughtTemplates.append(rule.name)
                }
                for tag in [thinking, thinking.replacingOccurrences(of: "thinking", with: "think")] {
                    if !one.displayText(tag).contains("让那封未拆的信留在灯下。") { cleaners.append(rule.name); break }
                }
                if html(rule.replacement) {
                    frontend.append(rule.name)
                    usesBridge = usesBridge || interactive(rule.replacement)
                }
            }
            guard !one.rules.isEmpty, rule.placement.isEmpty || rule.placement.contains(2) else { continue }
            let targetsChoices = rule.pattern.lowercased().contains("small") || !one.displayText(choices).contains("<small>")
            guard targetsChoices else { continue }
            if rule.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { removers.append(rule.name) }
            if display && html(rule.replacement) { cards.append(rule.name) }
        }
        var items: [StoryPresetDiagnosticItem] = []
        func item(_ category: StoryPresetDiagnosticItem.Category, _ title: String, _ severity: StoryPresetDiagnosticItem.Severity,
                  _ summary: String, _ names: [String] = []) {
            items.append(.init(id: category.rawValue, category: category, title: title, severity: severity, summary: summary, matchedRuleNames: names))
        }
        let thought = mentions(["心理透视", "真实想法", "反引号", "<thought>", "<inner>", "斜体"]) || entries.contains { entry in
            StoryProseInlineParser.parse(entry).contains { span in
                switch span { case .innerThought, .italic: return true; default: return false }
            }
        }
        item(.innerThought, "内心想法", thought ? .ok : .inactive,
             (thought ? "检测到内心或斜体格式。" : "未发现相关要求。") + "反引号、<thought> 与 <inner> 标记为内心想法；单星号独立显示为斜体。")
        let cot = mentions(["<thinking>", "<think>", "<think_nya", "<report_nya", "<thought_process>", "cot"])
        let panelNote: String
        if thoughtTemplates.isEmpty {
            panelNote = ""
        } else if blockRenderEnabled {
            panelNote = "检测到思考段的网页模板。实际命中时，可在适用楼层展开思考卡，再打开「预设思考面板」。"
        } else {
            panelNote = "检测到思考段的网页模板。打开块渲染后，可在适用楼层查看命中的面板。"
        }
        let thoughtRules = cleaners + thoughtTemplates.filter { !cleaners.contains($0) }
        item(.thinkingCoT, "思维链", cot || !thoughtRules.isEmpty ? .ok : .inactive,
             (cleaners.isEmpty ? "" : "部分显示规则会清除思考。") + "阅境单独保留思考文字，默认折叠。" + panelNote, thoughtRules)
        let conflict = !removers.isEmpty && !cards.isEmpty
        let options = mentions(["<small>", "1️⃣"]) || !removers.isEmpty || !cards.isEmpty
        item(.actionChoices, "行动选项", conflict ? .attention : options ? .ok : .inactive,
             conflict ? "删除 <small> 与前端卡片规则同时启用，请核对作用阶段和执行顺序，以免选项消失。" : "可从保留的 <small> 块提取行动选项和 tips。", removers + cards)
        let hasHTML = entries.contains(where: html) || !frontend.isEmpty || usesBridge
        let blocked = hasHTML && !blockRenderEnabled || usesBridge && !interactiveBridgeEnabled
        item(.frontendHTML, "前端渲染", blocked ? .attention : hasHTML ? .ok : .inactive,
             !hasHTML ? "未发现前端输出。" : !blockRenderEnabled ? "小白X块渲染已关闭，前端卡片不会渲染。" : usesBridge && !interactiveBridgeEnabled ? "交互桥已关闭，卡片操作可能不可用。" : "已启用相应渲染开关；诊断不会执行脚本。", frontend)
        func counts(_ stage: StoryRegexRule.Stage) -> String {
            let selected = rules.filter { $0.stages.contains(stage) }, enabled = selected.filter(\.enabled).count
            return "启用 \(enabled) / 禁用 \(selected.count - enabled)"
        }
        item(.regexPipeline, "正则管道", !suspicious.isEmpty ? .attention : rules.contains(where: \.enabled) ? .ok : .inactive,
             "显示：\(counts(.display))；历史：\(counts(.promptHistory))。" + (suspicious.isEmpty ? "" : "存在不兼容、无可用阶段或能匹配空文本的规则。"), suspicious)
        return .init(items: items, samplePreview: preview(using: StoryRegexPipeline().addingPresetRules(rules)))
    }

    private static func preview(using pipeline: StoryRegexPipeline) -> StoryPresetSamplePreview {
        let raw = thinking + "\n灯芯轻响。`他还会回来吗？` 她*拢紧披肩*，望向门缝。\n" + choices
        let split = StoryThinkingExtractor.extract(from: raw)
        let parsed = StoryActionSuggestions.extractSmallBlock(from: pipeline.displayText(split.prose))
        var inner = false, html = false
        for segment in StoryFrontendBlockParser.split(parsed.prose) {
            switch segment {
            case .html, .inlineHTML: html = true
            case .prose(let text), .comment(let text), .details(_, let text):
                inner = inner || StoryProseInlineParser.parse(text).contains { if case .innerThought = $0 { return true }; return false }
            }
        }
        return .init(rawSample: raw, extractedThinking: split.thinking, displayProse: parsed.prose,
                     extractedChoices: parsed.choices, extractedTips: parsed.tips, hasInnerThoughtSpans: inner, hasFrontendHTMLBlock: html)
    }
}
