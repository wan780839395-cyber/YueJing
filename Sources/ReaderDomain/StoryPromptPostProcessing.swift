import Foundation

/// SillyTavern-compatible chat completion prompt post-processing modes.
/// Transforms assembled `messages` after preset ordering and context trimming,
/// right before wire encoding or browser request hooks.
public enum StoryPromptPostProcessing: String, Codable, CaseIterable, Sendable, Hashable {
    case none = ""
    case merge = "merge"
    case mergeTools = "merge_tools"
    case semi = "semi"
    case semiTools = "semi_tools"
    case strict = "strict"
    case strictTools = "strict_tools"
    case single = "single"

    /// Parse SillyTavern's `custom_prompt_post_processing` / `ForcedPostProcessing.mode` values.
    public init?(tavernValue raw: String?) {
        guard let raw else {
            self = .none
            return
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "", "none": self = .none
        case "merge": self = .merge
        case "merge_tools": self = .mergeTools
        case "semi": self = .semi
        case "semi_tools": self = .semiTools
        case "strict": self = .strict
        case "strict_tools": self = .strictTools
        case "single": self = .single
        default: return nil
        }
    }

    public var displayTitle: String {
        switch self {
        case .none: "无（保持原样）"
        case .merge: "合并连续同角色（Merge）"
        case .mergeTools: "合并同角色 · 含工具（Merge + Tools）"
        case .semi: "半严格（Semi-strict）"
        case .semiTools: "半严格 · 含工具（Semi-strict + Tools）"
        case .strict: "严格交替（Strict）"
        case .strictTools: "严格交替 · 含工具（Strict + Tools）"
        case .single: "单用户消息（Single）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none: "无后处理"
        case .merge: "后处理:合并"
        case .mergeTools: "后处理:合并(工具)"
        case .semi: "后处理:半严格"
        case .semiTools: "后处理:半严格(工具)"
        case .strict: "后处理:严格"
        case .strictTools: "后处理:严格(工具)"
        case .single: "后处理:单用户"
        }
    }

    public var summary: String {
        switch self {
        case .none:
            "按预设和上下文原样发送消息，不做角色合并或改写。"
        case .merge, .mergeTools:
            "合并相邻且角色相同的消息，保留首尾系统提示，适合大多数反代与 Gemini / Claude 接口。"
        case .semi, .semiTools:
            "仅保留开头 system 消息，将中间穿插的 system 转为 user 后合并连续同角色，适合不支持多段 system 的接口。"
        case .strict, .strictTools:
            "仅保留开头 system，中间 system 转 user，合并同角色并确保首条对话为 user，满足严格 user/assistant 交替要求（如 DeepSeek / Claude）。"
        case .single:
            "将全部消息合并为一条 user 消息发送，适合只接受单轮输入的特殊接口。"
        }
    }

    /// Resolve effective post-processing mode between preset and model runtime.
    /// Explicit model configuration takes effect unless the preset forces a non-empty mode.
    public static func resolve(
        presetForced: StoryPromptPostProcessing? = nil,
        presetDefault: StoryPromptPostProcessing? = nil,
        runtime: StoryPromptPostProcessing
    ) -> StoryPromptPostProcessing {
        if let presetForced, presetForced != .none { return presetForced }
        if runtime != .none { return runtime }
        if let presetDefault, presetDefault != .none { return presetDefault }
        return .none
    }

    public func apply(
        to messages: [StoryModelMessage],
        separator: String = "\n\n",
        strictPlaceholder: String = "[Start a new Chat]"
    ) -> [StoryModelMessage] {
        guard !messages.isEmpty, self != .none else { return messages }
        switch self {
        case .none:
            return messages
        case .single:
            let nonEmpty = messages.filter { !$0.content.isEmpty }
            let joined = nonEmpty.map(\.content).joined(separator: separator)
            var single = StoryModelMessage(
                role: "user",
                content: joined,
                turnSequence: messages.compactMap(\.turnSequence).last
            )
            single.sources = messages.flatMap(\.sources)
            return [single]
        case .merge, .mergeTools:
            return Self.mergeConsecutiveRoles(messages, separator: separator)
        case .semi, .semiTools:
            let converted = Self.convertNonLeadingSystemToUser(messages)
            return Self.mergeConsecutiveRoles(converted, separator: separator)
        case .strict, .strictTools:
            let converted = Self.convertNonLeadingSystemToUser(messages)
            var merged = Self.mergeConsecutiveRoles(converted, separator: separator)
            if let firstNonSystem = merged.firstIndex(where: { $0.role != "system" }),
               merged[firstNonSystem].role == "assistant" {
                merged.insert(StoryModelMessage(role: "user", content: strictPlaceholder), at: firstNonSystem)
            }
            return merged
        }
    }

    private static func convertNonLeadingSystemToUser(_ messages: [StoryModelMessage]) -> [StoryModelMessage] {
        var seenNonSystem = false
        return messages.map { message in
            if message.role == "system" {
                if !seenNonSystem { return message }
                var converted = StoryModelMessage(
                    role: "user",
                    content: message.content,
                    turnSequence: message.turnSequence
                )
                converted.sources = message.sources
                converted.browserExtensionDepth = message.browserExtensionDepth
                return converted
            } else {
                seenNonSystem = true
                return message
            }
        }
    }

    private static func mergeConsecutiveRoles(
        _ messages: [StoryModelMessage],
        separator: String
    ) -> [StoryModelMessage] {
        var result: [StoryModelMessage] = []
        result.reserveCapacity(messages.count)
        for message in messages {
            let mergeableRole = message.role == "system" || message.role == "user" || message.role == "assistant"
            if mergeableRole, let last = result.last, last.role == message.role {
                let combined: String
                if last.content.isEmpty { combined = message.content }
                else if message.content.isEmpty { combined = last.content }
                else { combined = last.content + separator + message.content }
                var joined = StoryModelMessage(
                    role: last.role,
                    content: combined,
                    turnSequence: message.turnSequence ?? last.turnSequence
                )
                joined.sources = last.sources + message.sources
                joined.browserExtensionDepth = last.browserExtensionDepth ?? message.browserExtensionDepth
                result[result.count - 1] = joined
            } else {
                result.append(message)
            }
        }
        return result
    }
}
