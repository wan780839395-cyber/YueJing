import Foundation

// No associated values may contain request/response bytes, URL or provider diagnostics.
public enum StoryModelTransportError: LocalizedError, Equatable {
    public var errorDescription: String? {
        switch self {
        case .http(let status):
            if status == 401 || status == 403 { return "服务拒绝授权，请检查密钥及模型权限。" }
            if status == 429 { return "服务限流或额度不足，未自动重发。" }
            switch status {
            case 524, 504: return "网关超时 (HTTP \(status))，连接中断未自动重发；如已流出部分正文将保留供您恢复。"
            case 502: return "网关响应无效 (HTTP 502)，未自动重发；如已流出部分正文将保留供您恢复。"
            case 503: return "服务暂不可用 (HTTP 503)，未自动重发；如已流出部分正文将保留供您恢复。"
            default: break
            }
            return "服务返回 HTTP \(status)，未保存本回合。"
        case .refusal: return "模型拒绝了这次生成，未保存本回合。"
        case .empty: return "服务没有返回正文，未保存本回合。"
        case .length: return "服务因输出长度限制而停止，未保存不完整正文。"
        case .truncated, .network: return "连接失败或回复中断，未自动重发；服务方可能已处理请求。"
        case .unsupportedTools: return "本次返回了工具调用，而不是故事正文。"
        case .toolCallingUnsupported: return "当前渠道或模型不支持工具调用，请更换渠道或关闭工具。"
        case .toolRoundLimit: return "工具调用已达到轮次上限，未保存本回合。"
        case .responseTooLarge, .lineTooLong: return "服务回复超出接收上限，未保存本回合。"
        case .unsupportedResponse, .malformed, .providerError: return "服务响应不符合本次文本生成协议，未保存本回合。"
        }
    }

    case http(Int), network, unsupportedResponse, malformed, providerError
    case refusal, unsupportedTools, length, empty, truncated, responseTooLarge, lineTooLong
    case toolCallingUnsupported, toolRoundLimit

    // Inspect only bounded diagnostics; never expose request data or provider text in errors.
    static func rejectsTools(_ data: Data) -> Bool {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = root?["error"] as? [String: Any] ?? root
        let fields = ["code", "type", "param", "message", "detail", "error"].compactMap { error?[$0] as? String }
        let diagnostic = root == nil ? String(decoding: data, as: UTF8.self) : fields.joined(separator: " ")
        let text = diagnostic.lowercased().replacingOccurrences(of: "_", with: " ")
        let feature = ["tools", "tool choice", "tool use", "tool call", "function call", "工具调用"]
        let rejection = ["not support", "unsupported", "doesn't support", "no endpoints found that support", "unknown parameter",
                         "unknown argument", "unrecognized", "not allowed", "not permitted", "not available", "不支持"]
        return feature.contains(where: { text.contains($0) }) && rejection.contains(where: { text.contains($0) })
    }
}

struct StoryToolCall: Sendable {
    var id = "", name = "", arguments = ""
}

struct StoryModelReply: Sendable {
    let text: String, calls: [StoryToolCall]
}

/// Byte-oriented framing: URLSession.AsyncBytes.lines would allocate an unbounded line first.
public struct StoryModelSSEParser: Sendable {
    public enum Format: Sendable { case stream, json }
    public static let maxBytes = StoryBuffer.maxBytes

    public let format: Format
    private var total = 0
    private var line = Data()
    private var payload = Data() // One SSE event, or one bounded JSON response.
    private var firstLine = true
    private var skipLF = false
    private var stopped = false
    private let allowsTools: Bool
    private var calls: [Int: StoryToolCall] = [:]
    public var hasToolOutput: Bool { !calls.isEmpty }
    private var toolStop = false
    private var errorEvent = false
    public private(set) var done = false
    public var hasTerminalStop: Bool { stopped || done }
    public private(set) var text = ""
    private var inReasoning = false
    private var hasProse = false

    public init(format: Format, allowsTools: Bool = false) { self.format = format; self.allowsTools = allowsTools }

    /// True only when a complete event appended visible text.
    public mutating func feed(_ byte: UInt8) throws -> Bool {
        guard total < Self.maxBytes else { throw StoryModelTransportError.responseTooLarge }
        total += 1
        if format == .json { payload.append(byte); return false }
        if skipLF {
            skipLF = false
            if byte == 10 { return false }
        }
        if byte == 10 || byte == 13 {
            skipLF = byte == 13
            defer { line.removeAll(keepingCapacity: true); firstLine = false }
            return try processLine()
        }
        line.append(byte)
        return false
    }

    private mutating func processLine() throws -> Bool {
        if firstLine && line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        guard let field = String(data: line, encoding: .utf8) else { throw StoryModelTransportError.malformed }
        if field.isEmpty {
            if errorEvent { throw allowsTools && StoryModelTransportError.rejectsTools(payload) ? StoryModelTransportError.toolCallingUnsupported : .providerError }
            guard !payload.isEmpty else { return false }
            defer { payload.removeAll(keepingCapacity: true) }
            // Each data field contributes one LF, removed at dispatch per SSE framing.
            payload.removeLast()
            if payload.elementsEqual("[DONE]".utf8) { done = true; return false }
            return try consume(payload)
        }
        let colon = field.firstIndex(of: ":") ?? field.endIndex
        let name = field[..<colon]
        var value = field[colon...].dropFirst()
        if value.first == " " { value = value.dropFirst() }
        if name == "event" { errorEvent = value == "error"; return false }
        guard name == "data" else { return false } // heartbeat, id, retry, etc.
        payload.append(contentsOf: value.utf8)
        payload.append(10)
        return false
    }

    private struct Present: Decodable { init(from decoder: Decoder) throws {} }
    private struct Packet: Decodable {
        let error: Present?
        let choices: [Choice]?
        let usage: Present?
    }
    private struct Choice: Decodable {
        let index: Int?
        let finish_reason: String?
        let delta: Message?
        let message: Message?
    }
    private struct Message: Decodable {
        let role: String?
        let content: String?
        let reasoning_content: String?, reasoning: String?
        let refusal: Present?
        let tool_calls: [Fragment]?
        let function_call: Present?
    }

    private struct Fragment: Decodable {
        struct Function: Decodable { let name: String?, arguments: String? }
        let index: Int?, id: String?, type: String?, function: Function?
    }

    private mutating func consume(_ data: Data) throws -> Bool {
        guard let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
            throw StoryModelTransportError.malformed
        }
        if packet.error != nil { throw allowsTools && StoryModelTransportError.rejectsTools(data) ? StoryModelTransportError.toolCallingUnsupported : .providerError }
        if format == .stream, packet.choices?.isEmpty == true, packet.usage != nil { return false }
        guard let choices = packet.choices, choices.count == 1, let choice = choices.first,
              choice.index == nil || choice.index == 0 else { throw StoryModelTransportError.malformed }
        let message = format == .stream ? choice.delta : choice.message
        if message?.refusal != nil { throw StoryModelTransportError.refusal }
        if message?.function_call != nil || (!allowsTools && message?.tool_calls != nil) { throw StoryModelTransportError.unsupportedTools }
        switch choice.finish_reason {
        case "length": throw StoryModelTransportError.length
        case "content_filter", "refusal": throw StoryModelTransportError.refusal
        case "tool_calls" where allowsTools: break
        case "tool_calls", "function_call": throw StoryModelTransportError.unsupportedTools
        case "stop", nil: break
        default: throw StoryModelTransportError.unsupportedResponse
        }
        guard !stopped, choice.delta == nil || choice.message == nil,
              message != nil || (format == .stream && choice.finish_reason != nil && choice.message == nil),
              message?.role == nil || message?.role == "assistant" else { throw StoryModelTransportError.malformed }
        for (offset, fragment) in (message?.tool_calls ?? []).enumerated() {
            guard let i = fragment.index ?? (format == .json ? offset : nil), (0..<32).contains(i),
                  fragment.type == nil || fragment.type == "function" else { throw StoryModelTransportError.malformed }
            calls[i, default: StoryToolCall()].id += fragment.id ?? ""
            calls[i, default: StoryToolCall()].name += fragment.function?.name ?? ""
            calls[i, default: StoryToolCall()].arguments += fragment.function?.arguments ?? ""
        }
        toolStop = choice.finish_reason == "tool_calls"
        stopped = choice.finish_reason == "stop" || toolStop
        let reasoning = [message?.reasoning_content, message?.reasoning].compactMap { $0 }.first { !$0.isEmpty }
        if let reasoning {
            if !inReasoning { text += "<thinking>\n"; inReasoning = true }
            text += reasoning
        }
        if let content = message?.content, !content.isEmpty {
            closeReasoning()
            if !hasProse { hasProse = !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            text.append(content)
            return true
        }
        return reasoning != nil
    }

    private mutating func closeReasoning() {
        if inReasoning { text += "\n</thinking>\n\n"; inReasoning = false }
    }

    public mutating func finish() throws -> String {
        try finishReply().text
    }

    mutating func finishReply() throws -> StoryModelReply {
        if format == .json {
            guard !payload.isEmpty else { throw StoryModelTransportError.empty }
            _ = try consume(payload)
        }
        // An incomplete SSE trailer cannot invalidate an already dispatched terminal event.
        guard hasTerminalStop else { throw StoryModelTransportError.truncated }
        closeReasoning()
        if !calls.isEmpty || toolStop {
            let ordered = (0..<calls.count).compactMap { calls[$0] }
            guard toolStop, !ordered.isEmpty, ordered.count == calls.count, Set(ordered.map(\.id)).count == ordered.count,
                  ordered.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else { throw StoryModelTransportError.malformed }
            return .init(text: text, calls: ordered)
        }
        guard hasProse else { throw StoryModelTransportError.empty }
        return .init(text: text, calls: [])
    }
}
