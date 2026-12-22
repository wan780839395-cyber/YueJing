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
        case .unsupportedTools: return "收到未授权或不匹配的工具调用，未保存本回合。"
        case .toolCallingUnsupported: return "当前渠道或模型不支持工具调用，请更换渠道或关闭工具。"
        case .toolRoundLimit: return "本回合已用完工具续调轮数，未保存本回合。可在工具调用设置中调整。"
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
        let feature = ["tools", "tool choice", "tool use", "tool call", "functions", "function call", "function declaration",
                       "functiondeclarations", "functioncallingconfig", "parametersjsonschema", "工具调用"]
        let rejection = ["not support", "unsupported", "doesn't support", "no endpoints found that support", "unknown parameter",
                         "unknown argument", "unrecognized", "not allowed", "not permitted", "not available", "不支持"]
        return feature.contains(where: { text.contains($0) }) && rejection.contains(where: { text.contains($0) })
    }
}

struct StoryToolCall: Sendable {
    var id = "", name = "", arguments = ""
    var legacy = false
    var thoughtSignature: String? = nil
}

struct StoryModelReply: Sendable {
    let text: String, calls: [StoryToolCall]
    var geminiParts: [StoryGeminiPart]? = nil
}

/// Byte-oriented framing: URLSession.AsyncBytes.lines would allocate an unbounded line first.
public struct StoryModelSSEParser: Sendable {
    public enum Format: Sendable { case stream, json }
    public static let maxBytes = StoryBuffer.maxBytes

    public private(set) var format: Format
    private var total = 0
    private var line = Data()
    private var payload = Data() // One SSE event, or one bounded JSON response.
    private var firstLine = true
    private var skipLF = false
    private var stopped = false
    private let allowsTools: Bool
    private let protocolKind: StoryModelProtocol
    private var matcher: StoryStopMatcher
    private var calls: [Int: StoryToolCall] = [:]
    private var geminiParts: [StoryGeminiPart] = []
    public var hasToolOutput: Bool { !calls.isEmpty }
    private var toolStop = false
    private var errorEvent = false
    public private(set) var done = false
    public var hasTerminalStop: Bool { stopped || done }
    public private(set) var text = ""
    private(set) var receivedBody = false
    private(set) var receivedUsage: StoryTaskUsage?
    private var inReasoning = false
    private var hasProse = false
    private let includeReasoning: Bool

    public init(format: Format, allowsTools: Bool = false, protocolKind: StoryModelProtocol = .chat,
                stopSequences: [String] = [], includeReasoning: Bool = true) {
        self.format = format
        self.includeReasoning = includeReasoning
        self.protocolKind = protocolKind
        self.allowsTools = allowsTools && protocolKind != .text
        self.matcher = StoryStopMatcher(stopSequences)
    }

    // Some gateways buffer an SSE request and label the resulting JSON
    // as a stream (or the reverse). Decide only at the start of an HTTP
    // reply. Never reinterpret an invalid packet halfway through a turn.
    enum OpeningByte { case prefix, json, event, other }

    static func openingByte(_ byte: UInt8) -> OpeningByte {
        switch byte {
        case 9, 10, 13, 32, 0xef, 0xbb, 0xbf: return .prefix
        case UInt8(ascii: "{"): return .json
        // A comment, data:, id:, event: or retry:.
        default: return ":dier".utf8.contains(byte) ? .event : .other
        }
    }

    mutating func recognizeHTTPBody(startingWith byte: UInt8) -> Bool {
        let actual: Format
        switch Self.openingByte(byte) {
        case .prefix: return false
        case .other: return true
        case .json: actual = .json
        case .event: actual = .stream
        }
        if format != actual {
            // Only whitespace / BOM has been read. Keep its byte cost.
            line.removeAll()
            payload.removeAll()
            firstLine = true
            skipLF = false
            format = actual
        }
        return true
    }

    /// True only when a complete event appended visible text.
    public mutating func feed(_ byte: UInt8) throws -> Bool {
        guard !matcher.stopped else { return false }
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
            if payload.elementsEqual("[DONE]".utf8) {
                guard protocolKind != .gemini || stopped else { throw StoryModelTransportError.truncated }
                done = true
                let tail = matcher.finish()
                return appendProse(tail)
            }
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
        let usage: StoryTaskUsage.Report?
    }
    private struct Choice: Decodable {
        let index: Int?
        let finish_reason: String?
        let text: String?
        let delta: Message?
        let message: Message?
    }
    private struct Message: Decodable {
        let role: String?
        let content: String?
        let reasoning_content: String?, reasoning: String?
        let refusal: Present?
        let tool_calls: [Fragment]?
        let function_call: Fragment.Function?
    }

    private struct Fragment: Decodable {
        struct Function: Decodable { let name: String?, arguments: String? }
        struct Extras: Decodable {
            struct Google: Decodable { let thought_signature: String? }
            let google: Google?
        }
        let index: Int?, id: String?, type: String?, function: Function?
        let extra_content: Extras?
    }

    private mutating func consume(_ data: Data) throws -> Bool {
        if protocolKind == .gemini { return try consumeGemini(data) }
        guard let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
            throw StoryModelTransportError.malformed
        }
        if let usage = packet.usage { receivedUsage = usage.updating(receivedUsage) }
        if packet.error != nil { throw allowsTools && StoryModelTransportError.rejectsTools(data) ? StoryModelTransportError.toolCallingUnsupported : .providerError }
        if format == .stream, packet.choices?.isEmpty == true, packet.usage != nil { return false }
        guard let choices = packet.choices, choices.count == 1, let choice = choices.first,
              choice.index == nil || choice.index == 0 else { throw StoryModelTransportError.malformed }
        let message = format == .stream ? choice.delta : choice.message
        if message?.refusal != nil { throw StoryModelTransportError.refusal }
        if !allowsTools && (message?.function_call != nil || message?.tool_calls != nil) {
            throw StoryModelTransportError.unsupportedTools
        }
        switch choice.finish_reason {
        case "length": throw StoryModelTransportError.length
        case "content_filter", "refusal": throw StoryModelTransportError.refusal
        case "tool_calls", "function_call":
            guard allowsTools else { throw StoryModelTransportError.unsupportedTools }
        case "stop", nil: break
        default: throw StoryModelTransportError.unsupportedResponse
        }
        if protocolKind == .text {
            guard !stopped, choice.message == nil, choice.delta == nil,
                  choice.text != nil || (format == .stream && choice.finish_reason != nil) else {
                throw StoryModelTransportError.malformed
            }
            stopped = choice.finish_reason == "stop"
            return consumeProse(choice.text ?? "", terminal: stopped)
        }
        guard !stopped, choice.delta == nil || choice.message == nil,
              message != nil || (format == .stream && choice.finish_reason != nil && choice.message == nil),
              message?.role == nil || message?.role == "assistant" else { throw StoryModelTransportError.malformed }
        if let legacy = message?.function_call {
            guard message?.tool_calls == nil, calls.isEmpty || calls[0]?.legacy == true else {
                throw StoryModelTransportError.malformed
            }
            // Legacy responses have one unindexed call and no id. This local
            // key is scoped to this reply and never goes onto the wire.
            if calls.isEmpty { calls[0] = StoryToolCall(id: "legacy_function_call", legacy: true) }
            calls[0]?.name += legacy.name ?? ""
            calls[0]?.arguments += legacy.arguments ?? ""
        }
        if message?.tool_calls != nil, calls[0]?.legacy == true { throw StoryModelTransportError.malformed }
        for (offset, fragment) in (message?.tool_calls ?? []).enumerated() {
            // Store only received fragments. finishReply checks contiguity using calls.count,
            // so even an enormous sparse index cannot reserve or iterate up to that value.
            guard let i = fragment.index ?? (format == .json ? offset : nil), i >= 0,
                  fragment.type == nil || fragment.type == "function" else { throw StoryModelTransportError.malformed }
            calls[i, default: StoryToolCall()].id += fragment.id ?? ""
            calls[i, default: StoryToolCall()].name += fragment.function?.name ?? ""
            calls[i, default: StoryToolCall()].arguments += fragment.function?.arguments ?? ""
            // A signature is an opaque value attached to this specific call,
            // never a fragment of the arguments or part of the visible text.
            if let signature = fragment.extra_content?.google?.thought_signature, !signature.isEmpty {
                guard calls[i]?.thoughtSignature.map({ $0.utf8.elementsEqual(signature.utf8) }) ?? true else {
                    throw StoryModelTransportError.malformed
                }
                calls[i]?.thoughtSignature = signature
            }
        }
        toolStop = choice.finish_reason == "tool_calls" || choice.finish_reason == "function_call"
        if toolStop, (choice.finish_reason == "function_call") != (calls[0]?.legacy == true) {
            throw StoryModelTransportError.malformed
        }
        stopped = choice.finish_reason == "stop" || toolStop
        let reasoning = [message?.reasoning_content, message?.reasoning].compactMap { $0 }.first { !$0.isEmpty }
        if let reasoning {
            appendReasoning(reasoning)
        }
        return consumeProse(message?.content ?? "", terminal: stopped) || reasoning != nil
    }

    private struct GeminiPacket: Decodable {
        struct Feedback: Decodable { let blockReason: String? }
        struct Part: Decodable {
            let text: String?, thought: Bool?
            let thoughtSignature: String?
            let functionCall: Present?, functionResponse: Present?
            let inlineData: Present?, executableCode: Present?, codeExecutionResult: Present?
        }
        struct Content: Decodable { let role: String?, parts: [Part]? }
        struct Candidate: Decodable { let index: Int?, finishReason: String?, content: Content? }
        let error: Present?
        let usageMetadata: StoryTaskUsage.Report?
        let promptFeedback: Feedback?
        let candidates: [Candidate]?
    }

    private mutating func consumeGemini(_ data: Data) throws -> Bool {
        guard let packet = try? JSONDecoder().decode(GeminiPacket.self, from: data) else {
            throw StoryModelTransportError.malformed
        }
        if let usage = packet.usageMetadata { receivedUsage = usage.updating(receivedUsage) }
        if packet.error != nil { throw StoryModelTransportError.providerError }
        if let reason = packet.promptFeedback?.blockReason, reason != "BLOCK_REASON_UNSPECIFIED" {
            throw StoryModelTransportError.refusal
        }
        if format == .stream, packet.candidates?.isEmpty != false, packet.usageMetadata != nil { return false }
        guard let candidates = packet.candidates, candidates.count == 1, let result = candidates.first,
              result.index == nil || result.index == 0 else { throw StoryModelTransportError.malformed }
        switch result.finishReason {
        case "MAX_TOKENS": throw StoryModelTransportError.length
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY":
            throw StoryModelTransportError.refusal
        case "MALFORMED_FUNCTION_CALL", "UNEXPECTED_TOOL_CALL": throw StoryModelTransportError.unsupportedTools
        case "STOP", "FINISH_REASON_UNSPECIFIED", nil: break
        default: throw StoryModelTransportError.unsupportedResponse
        }
        let parts = result.content?.parts ?? []
        guard !stopped, !parts.isEmpty || result.finishReason == "STOP",
              result.content?.role == nil || result.content?.role == "model" else {
            throw StoryModelTransportError.malformed
        }
        let hasCalls = parts.contains { $0.functionCall != nil }
        if hasCalls && !allowsTools { throw StoryModelTransportError.unsupportedTools }
        let invocations = hasCalls ? try StoryGeminiTools.calls(in: data) : [:]
        var changed = false
        for (index, part) in parts.enumerated() {
            if part.functionResponse != nil { throw StoryModelTransportError.unsupportedTools }
            let invocation = invocations[index]
            guard part.text != nil || invocation != nil || part.thoughtSignature != nil,
                  part.inlineData == nil, part.executableCode == nil, part.codeExecutionResult == nil else {
                throw StoryModelTransportError.unsupportedResponse
            }
            if let invocation {
                guard part.text == nil, !matcher.stopped else { throw StoryModelTransportError.malformed }
                let nextIndex = calls.count
                calls[nextIndex] = invocation
            }
            if allowsTools {
                geminiParts.append(StoryGeminiPart(text: part.text, thought: part.thought,
                                                   signature: part.thoughtSignature, call: invocation))
            }
            if done { continue }
            guard let chunk = part.text, !chunk.isEmpty else { continue }
            if part.thought == true {
                appendReasoning(chunk)
                changed = true
            } else if consumeProse(chunk, terminal: false) { changed = true }
        }
        if result.finishReason == "STOP" {
            stopped = true
            toolStop = !calls.isEmpty
            if consumeProse("", terminal: true) { changed = true }
        }
        if matcher.stopped && !calls.isEmpty { throw StoryModelTransportError.malformed }
        return changed
    }

    private mutating func appendReasoning(_ value: String) {
        // A provider note can itself contain closing tags or example arrays.
        // Keep it separate from the answer at the wire boundary.
        guard includeReasoning else { return }
        if !inReasoning { text += "<thinking>\n"; inReasoning = true }
        // Provider metadata may itself include delimiters. Keep it inside the
        // display wrapper so it cannot become prose on the next tool round.
        if allowsTools && protocolKind == .chat {
            text += value.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\u{60}", with: "&#96;")
        } else {
            text += value
        }
    }

    private mutating func consumeProse(_ value: String, terminal: Bool) -> Bool {
        if !value.isEmpty { receivedBody = true }
        var visible = matcher.append(value)
        if matcher.stopped { stopped = true; done = true }
        if terminal { visible.append(matcher.finish()) }
        return appendProse(visible)
    }

    private mutating func appendProse(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        closeReasoning()
        if !hasProse { hasProse = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        text.append(value)
        return true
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
            if protocolKind == .gemini {
                let providedIDs = ordered.map(\.id).filter { !$0.isEmpty }
                guard toolStop, !ordered.isEmpty, ordered.count == calls.count,
                      providedIDs.count == Set(providedIDs).count else { throw StoryModelTransportError.malformed }
                return .init(text: text, calls: ordered, geminiParts: geminiParts)
            }
            guard toolStop, !ordered.isEmpty, ordered.count == calls.count, Set(ordered.map(\.id)).count == ordered.count,
                  ordered.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else { throw StoryModelTransportError.malformed }
            return .init(text: text, calls: ordered)
        }
        guard hasProse else { throw StoryModelTransportError.empty }
        return .init(text: text, calls: [], geminiParts: protocolKind == .gemini && allowsTools ? [] : nil)
    }
}
