import Foundation

public extension StoryQuickAction {
    var participatesInGeneration: Bool {
        guard isActive, offersEventPreviews == true, let button = quickReply else { return false }
        return button.beforeGeneration || button.automationID != nil
    }
}

public struct StoryGenerationQuickReply: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let event: String
    public let plan: StoryQuickReplyPlan
    public let skipped: String?
    public let needsConfirmation: Bool
}

public extension StoryGenerationDraft {
    var quickReplyEffects: [StoryGenerationQuickReply] { hookWrite?.generationReplies ?? [] }
    var requiresQuickReplyReview: Bool { quickReplyEffects.contains(where: \.needsConfirmation) }

    func matchesQuickReplies(_ current: [StoryQuickAction]) -> Bool {
        if generationType == .quiet || generationType == .impersonate { return true }
        let original = hookWrite?.quickReplies ?? []
        if original.isEmpty { return !current.contains(where: \.participatesInGeneration) }
        return current == original
    }
}

extension StoryTavernHookWrite {
    /// nil is the pre-generation phase. A non-nil set describes the actual
    /// accepted, non-secret world info in this draw (including an empty draw).
    /// No additional message or network request may be hidden inside a generation.
    mutating func runQuickReplies(activations: Set<String>?, turns: [StoryTurn],
                                  input: String, canReplaceInput: Bool) throws -> String {
        guard !quickReplies.isEmpty else { return input }
        var text = input
        let automatic = Set(quickReplies.filter { $0.autoApplyLocalVariables == true }.map(\.id))
        var visited = Set<UUID>()
        for action in quickReplies where action.participatesInGeneration {
            try Task.checkCancellation()
            guard let script = action.quickReply, visited.insert(action.id).inserted else { continue }
            let phase: String
            if let activations {
                guard let key = script.automationID, activations.contains(key) else { continue }
                phase = "世界书命中 · " + key
            } else {
                guard script.beforeGeneration else { continue }
                phase = "生成前"
            }
            let plan = try StoryQuickReplyProgram.preview(action, session: session, turns: turns,
                draft: text, variables: value.variables, globals: globals, automatic: true, library: quickReplies)
            let skipped: String?
            if let reason = plan.unsupported {
                skipped = "未支持的命令或格式 · " + reason
            } else if !plan.messages.isEmpty || (plan.requestReply && plan.draft == nil) {
                skipped = "此操作会另发消息，请在输入栏单独执行。"
            } else if let proposed = plan.draft, !canReplaceInput || proposed.allSatisfy(\.isWhitespace) {
                skipped = "本轮输入已固定或改写结果为空，可从输入栏单独采用。"
            } else {
                skipped = nil
                if let proposed = plan.draft { text = proposed }
                value.variables.merge(plan.updates) { _, new in new }
                globals.merge(plan.globals) { _, new in new }
                globals = StoryGlobalVariablesStore.visible(globals, sessionID: session.id, rewinding: rewinding)
            }
            let silent = skipped == nil && automatic.contains(action.id)
                && (plan.calls ?? []).allSatisfy { automatic.contains($0.id) }
                && plan.globals.isEmpty && plan.alerts.isEmpty && !plan.requestReply && plan.draft == nil
            generationReplies.append(.init(title: action.title, event: phase, plan: plan, skipped: skipped,
                                           needsConfirmation: !silent))
        }
        return text
    }
}
