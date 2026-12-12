import Foundation

/// Provenance is UI-only. It is never a field in an OpenAI message.
public enum StoryPromptSource: Equatable, Hashable, Sendable {
    case turn(Int)
    case preset(String, String)
    case worldBook
    case character
    case opening
    case attachment(String)
    case currentInput
    case plugin(String)
    case continuity
    case instruction
    case illustration

    public var label: String {
        switch self {
        case .turn(let n): return "第 \(n) 幕"
        case .preset(let id, let name): return name.isEmpty ? id : "\(name) · \(id)"
        case .worldBook: return "世界书"
        case .character: return "人物与身份"
        case .opening: return "开场白"
        case .attachment(let title): return "资料库 · \(title)"
        case .currentInput: return "本轮输入"
        case .plugin(let name): return "扩展 · \(name)"
        case .continuity: return "本局记忆"
        case .instruction: return "生成指令"
        case .illustration: return "插图指令"
        }
    }
}

public struct StoryContextReport: Equatable, Sendable {
    public let limit: Int?
    public let responseReserved: Int
    public let estimatedInput: Int
    public let toolTokens: Int
    public let omittedSequences: [Int]
    public let messageTokens: [Int]
    public internal(set) var firstIncludedMessageID = 0
    public internal(set) var modelContextOverride = false
    public internal(set) var earlierThanWindow: [Int] = []
    public internal(set) var trimmedToFit: [Int] = []
    public internal(set) var totals: [Cost] = []

    public struct Cost: Equatable, Sendable, Identifiable {
        public let label: String
        public let tokens: Int
        public var id: String { label }
    }

    /// Subtract stepwise. Even a very large manually configured response
    /// reservation can never overflow the integer used for diagnostics.
    public var availableInput: Int? { limit.map { max(0, $0 - responseReserved) } }
    public var exceedsEstimate: Bool {
        guard let limit else { return false }
        return estimatedInput > limit - responseReserved
    }
}

public enum StoryContextBudget {
    /// Offline estimate, not a tokenizer or a reason to reject a message. Latin runs
    /// average four bytes per token. Count CJK scalars separately instead of dividing
    /// the entire Unicode character count by four. Provider usage remains authoritative.
    public static func estimate(_ content: String) -> Int {
        var latin = 0, total = 0
        for scalar in content.unicodeScalars {
            if scalar.isASCII { latin += 1 }
            else {
                total += (latin + 3) / 4
                total += scalar.value > 0xFFFF ? 2 : 1
                latin = 0
            }
        }
        return total + (latin + 3) / 4
    }

    static func cost(_ message: StoryModelMessage) -> Int { 4 + estimate(message.content) }

    static func trim(_ messages: inout [StoryModelMessage], limit: Int?, reserved: Int,
                     tools: Int, protected: Set<Int>) -> [Int] {
        guard let limit, limit > 0 else { return [] }
        var remaining = limit - max(0, reserved)
        var costByTurn: [Int: Int] = [:]
        var total = tools
        for message in messages {
            let tokens = cost(message)
            total += tokens
            if let number = message.turnSequence { costByTurn[number, default: 0] += tokens }
        }
        if remaining < 0 { remaining = 0 }
        var removed = Set<Int>()
        // Always cut full turns from the oldest edge. Keep injected text, the latest
        // action, and missing-memory originals. Surface any remaining overage in preview.
        for sequence in costByTurn.keys.sorted() where total > remaining {
            if protected.contains(sequence) { continue }
            total -= costByTurn[sequence] ?? 0
            removed.insert(sequence)
        }
        messages.removeAll { $0.turnSequence.map(removed.contains) ?? false }
        return removed.sorted()
    }

    static func report(_ messages: [StoryModelMessage], limit: Int?, reserved: Int,
                       tools: Int, omissions: [Int]) -> StoryContextReport {
        let costs = messages.map(cost)
        var result = StoryContextReport(limit: limit, responseReserved: max(0, reserved), estimatedInput: costs.reduce(tools, +),
                                        toolTokens: tools, omittedSequences: omissions, messageTokens: costs)
        var buckets: [String: Int] = [:]
        for (message, count) in zip(messages, costs) {
            // A merged system message only costs one envelope. Count it once,
            // without attributing its whole text to every original component.
            let categories = Set(message.sources.map(category))
            let label = categories.count > 1 ? "合并的系统消息" : categories.first ?? "其他消息"
            buckets[label, default: 0] += count
        }
        if tools > 0 { buckets["工具定义"] = tools }
        result.totals = buckets.map { item in
            StoryContextReport.Cost(label: item.key, tokens: item.value)
        }.sorted { a, b in a.tokens == b.tokens ? a.label < b.label : a.tokens > b.tokens }
        return result
    }

    private static func category(_ source: StoryPromptSource) -> String {
        switch source {
        case .turn: return "对话历史"
        case .preset: return "预设"
        case .attachment: return "资料库"
        case .plugin: return "插件"
        default: return source.label
        }
    }
}
