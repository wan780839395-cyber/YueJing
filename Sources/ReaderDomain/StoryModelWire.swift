import Foundation

public enum StoryModelProtocol: String, Codable, CaseIterable, Sendable {
    case chat, text, gemini

    public var title: String {
        switch self {
        case .chat: return "OpenAI 聊天补全"
        case .text: return "OpenAI 文本补全"
        case .gemini: return "Gemini 原生"
        }
    }
}

public enum StoryTextTemplate: String, Codable, CaseIterable, Sendable {
    case roleLines, chatML, alpaca, llama3, custom

    public var title: String {
        switch self {
        case .roleLines: return "角色逐行"
        case .chatML: return "ChatML"
        case .alpaca: return "Alpaca"
        case .llama3: return "Llama 3"
        case .custom: return "自定义"
        }
    }

    public var stops: [String] {
        switch self {
        case .roleLines: return ["\nuser:", "\nsystem:"]
        case .chatML: return ["<|im_end|>", "<|im_start|>"]
        case .alpaca: return ["\n### Instruction:", "\n### System:"]
        case .llama3: return ["<|eot_id|>", "<|end_of_text|>"]
        case .custom: return []
        }
    }
}

/// These are user-edited model settings. Imported presets cannot supply a protocol or destination.
/// A nil selection keeps the author's preset and its request hooks in control.
/// Provider default explicitly omits the key, even if a hook added it.
public enum StoryReasoningEffort: String, Codable, CaseIterable, Sendable {
    case providerDefault, low, medium, high

    public var title: String {
        switch self {
        case .providerDefault: "渠道默认"
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        }
    }

    @discardableResult
    func apply(to body: inout [String: Any]) -> Bool {
        if self == .providerDefault { return body.removeValue(forKey: "reasoning_effort") != nil }
        guard body["reasoning_effort"] as? String != rawValue else { return false }
        body["reasoning_effort"] = rawValue
        return true
    }
}

public struct StoryModelProtocolSettings: Codable, Equatable, Sendable {
    public var kind: StoryModelProtocol = .chat
    public var template: StoryTextTemplate = .roleLines
    public var lineFormat = "{{role}}: {{content}}\n"
    public var responsePrefix = "assistant: "
    public var includeTemplateStops = true
    public var stopSequences: [String] = []
    private var chatEffort: StoryReasoningEffort?
    private var textEffort: StoryReasoningEffort?

    public var reasoningEffort: StoryReasoningEffort? {
        get {
            switch kind {
            case .chat: chatEffort
            case .text: textEffort
            case .gemini: nil
            }
        }
        set {
            switch kind {
            case .chat: chatEffort = newValue
            case .text: textEffort = newValue
            case .gemini: break
            }
        }
    }

    public init(kind: StoryModelProtocol = .chat, template: StoryTextTemplate = .roleLines,
                stopSequences: [String] = []) {
        self.kind = kind
        self.template = template
        self.stopSequences = stopSequences
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.template == rhs.template
            && lhs.chatEffort == rhs.chatEffort && lhs.textEffort == rhs.textEffort
            && lhs.lineFormat.utf8.elementsEqual(rhs.lineFormat.utf8)
            && lhs.responsePrefix.utf8.elementsEqual(rhs.responsePrefix.utf8)
            && lhs.includeTemplateStops == rhs.includeTemplateStops
            && lhs.stopSequences.elementsEqual(rhs.stopSequences) { $0.utf8.elementsEqual($1.utf8) }
    }

    public var issue: String? {
        if kind == .text && template == .custom && !lineFormat.contains("{{content}}") {
            return "自定义消息模板需要包含 {{content}}，以保留每条消息的正文。"
        }
        return nil
    }

    var stops: [String] {
        let builtIn = kind == .text && includeTemplateStops ? template.stops : []
        return builtIn + stopSequences
    }
}

enum StoryModelWireError: LocalizedError, Equatable {
    case unsupportedTools, unsupportedBridge, messages, format, stops, outputFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedTools: return "所选协议无法使用当前工具声明。请检查工具配置，或选择支持函数调用的 OpenAI 聊天补全或 Gemini 原生。"
        case .unsupportedBridge: return "当前协议无法完整表达插件要求的参数、工具或对话历史。请核对协议和插件设置，本次未转发。"
        case .messages: return "当前协议只能发送纯文本的系统、玩家与助手消息。请检查预设中的消息和模型设置。"
        case .format: return "自定义模板缺少 {{content}}，请修改后重试。"
        case .stops: return "停词需要填写文本或文本列表。"
        case .outputFormat: return "当前协议不能表达这项输出格式。请调整预设或切换为聊天补全。"
        }
    }
}

enum StoryModelWire {
    typealias Object = [String: Any]

    // The native preview and its editable chat projection must describe the
    // same GenerateContent controls. Only the provider conversion renames them.
    static let geminiFields = [
        "temperature": "temperature", "top_p": "topP", "top_k": "topK", "seed": "seed",
        "max_tokens": "maxOutputTokens", "max_completion_tokens": "maxOutputTokens",
        "stop": "stopSequences", "frequency_penalty": "frequencyPenalty", "presence_penalty": "presencePenalty"
    ]

    /// The preview and all secondary calls share this conversion. An already frozen body
    /// is returned byte-for-byte, including the original ordering and escaping.
    static func encode(configuration: StoryModelConfiguration, body: Data) throws -> Data {
        let settings = configuration.runtime.protocolSettings
        let addsStops = settings.stops.contains { !$0.isEmpty }
        if settings.kind == .chat && !addsStops && settings.reasoningEffort == nil { return body }
        guard var payload = try? JSONSerialization.jsonObject(with: body) as? Object else {
            throw StoryModelWireError.messages
        }
        // This is also the last conversion after an extension edits a request,
        // including a tool continuation. Keep unchanged frozen bytes intact.
        let changedEffort = settings.reasoningEffort?.apply(to: &payload) == true
        if settings.kind == .chat && !addsStops { return changedEffort ? try packed(payload) : body }
        if settings.kind != .chat {
            guard payload["functions"] == nil, payload["function_call"] == nil,
                  settings.kind == .gemini || (payload["tools"] == nil && payload["tool_choice"] == nil) else {
                throw StoryModelWireError.unsupportedTools
            }
            if payload["messages"] == nil {
                if settings.kind == .text, payload["prompt"] is String,
                   payload["model"] as? String == configuration.model { return changedEffort ? try packed(payload) : body }
                if settings.kind == .gemini, payload["contents"] is [Object] {
                    guard payload["tool_choice"] == nil else { throw StoryModelWireError.unsupportedTools }
                    if payload["tools"] != nil { _ = try StoryGeminiTools.requiresCall(body) }
                    return body
                }
                throw StoryModelWireError.messages
            }
        }
        let stops = try sequences(payload["stop"], adding: settings.stops)
        if settings.kind == .chat, !changedEffort, let existing = payload["stop"] as? [String],
           existing.elementsEqual(stops, by: { $0.utf8.elementsEqual($1.utf8) }) { return body }
        if !stops.isEmpty { payload["stop"] = stops }
        else if settings.kind != .chat { payload.removeValue(forKey: "stop") }
        if settings.kind == .chat {
            return try packed(payload)
        }
        guard let messages = payload["messages"] as? [Object], !messages.isEmpty else { throw StoryModelWireError.messages }
        let lines = try messages.map { item -> Line in
            guard let role = item["role"] as? String, ["system", "user", "assistant"].contains(role),
                  let content = item["content"] as? String, item["tool_calls"] == nil,
                  item["function_call"] == nil else { throw StoryModelWireError.messages }
            return Line(role: role, content: content)
        }
        switch settings.kind {
        case .chat:
            return body
        case .text:
            if let output = payload["response_format"] as? Object, output["type"] as? String == "text" {
                payload.removeValue(forKey: "response_format")
            }
            guard payload["response_format"] == nil else { throw StoryModelWireError.outputFormat }
            guard settings.issue == nil else { throw StoryModelWireError.format }
            payload.removeValue(forKey: "messages")
            let connectionFields: Set<String> = [
                "url", "baseurl", "customurl", "endpoint", "key", "apikey", "authorization",
                "headers", "customincludeheaders", "reverseproxy", "proxypassword", "xgoogapikey"
            ]
            payload = payload.filter { !connectionFields.contains($0.key.lowercased().filter(\.isLetter)) }
            payload["model"] = configuration.model
            payload["prompt"] = try prompt(lines, settings: settings)
            if let tokens = payload.removeValue(forKey: "max_completion_tokens") { payload["max_tokens"] = tokens }
            return try packed(payload)
        case .gemini:
            return try packed(gemini(lines, fields: payload))
        }
    }

    private static func packed(_ payload: Object) throws -> Data {
        let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard bytes.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return bytes
    }

    private struct Line {
        let role: String
        let content: String
    }

    private static func prompt(_ lines: [Line], settings: StoryModelProtocolSettings) throws -> String {
        var result = settings.template == .llama3 ? "<|begin_of_text|>" : ""
        var templates: [String: [String]] = [:]
        func append(_ segment: String) throws {
            guard segment.utf8.count <= StoryBuffer.maxBytes - result.utf8.count else { throw StoryGenerationError.budget }
            result.append(segment)
        }
        for line in lines {
            switch settings.template {
            case .roleLines: try append("\(line.role): \(line.content)\n")
            case .chatML: try append("<|im_start|>\(line.role)\n\(line.content)<|im_end|>\n")
            case .alpaca:
                let title = line.role == "assistant" ? "Response" : line.role == "user" ? "Instruction" : "System"
                try append("### \(title):\n\(line.content)\n\n")
            case .llama3:
                try append("<|start_header_id|>\(line.role)<|end_header_id|>\n\n\(line.content)<|eot_id|>")
            case .custom:
                // Append literal text, never recursively evaluating a player's own markers.
                if templates[line.role] == nil {
                    templates[line.role] = settings.lineFormat.replacingOccurrences(of: "{{role}}", with: line.role)
                        .components(separatedBy: "{{content}}")
                }
                for (index, segment) in (templates[line.role] ?? []).enumerated() {
                    if index != 0 { try append(line.content) }
                    try append(segment)
                }
            }
        }
        switch settings.template {
        case .roleLines: result += "assistant: "
        case .chatML: result += "<|im_start|>assistant\n"
        case .alpaca: result += "### Response:\n"
        case .llama3: result += "<|start_header_id|>assistant<|end_header_id|>\n\n"
        case .custom: try append(settings.responsePrefix)
        }
        return result
    }

    private static func gemini(_ lines: [Line], fields: Object) throws -> Object {
        var leading: [[String: String]] = []
        var contents: [Object] = []
        var activeRole: String?
        var activeParts: [[String: String]] = []
        for (index, line) in lines.enumerated() {
            // With no greeting or player action, the first speaker can be prompted by
            // system entries alone. Send the final instruction as a labeled content part
            // to satisfy Gemini's contents requirement without inventing a player line.
            if line.role == "system", activeRole == nil, index < lines.count - 1 {
                leading.append(["text": line.content])
                continue
            }
            // Do not move an in-history system instruction ahead of the turns it qualifies.
            let role = line.role == "assistant" ? "model" : "user"
            let text = line.role == "system" ? "[System]\n" + line.content : line.content
            if activeRole == role {
                activeParts.append(["text": "\n" + text])
            } else {
                if let activeRole { contents.append(["role": activeRole, "parts": activeParts]) }
                activeRole = role
                activeParts = [["text": text]]
            }
        }
        if let activeRole { contents.append(["role": activeRole, "parts": activeParts]) }
        guard !contents.isEmpty else { throw StoryModelWireError.messages }
        var payload: Object = ["contents": contents]
        if !leading.isEmpty { payload["systemInstruction"] = ["parts": leading] }
        var generation: Object = [:]
        for (key, target) in geminiFields {
            if key == "max_tokens" && fields["max_completion_tokens"] != nil { continue }
            if let value = fields[key] { generation[target] = value }
        }
        if let format = fields["response_format"] as? Object {
            switch format["type"] as? String {
            case "text": break
            case "json_object": generation["responseMimeType"] = "application/json"
            case "json_schema":
                guard let details = format["json_schema"] as? Object, let schema = details["schema"] as? Object else {
                    throw StoryModelWireError.outputFormat
                }
                generation["responseMimeType"] = "application/json"
                generation["responseJsonSchema"] = schema
            default: throw StoryModelWireError.outputFormat
            }
        }
        if !generation.isEmpty { payload["generationConfig"] = generation }
        try StoryGeminiTools.install(from: fields, into: &payload)
        return payload
    }

    private static func sequences(_ value: Any?, adding configured: [String]) throws -> [String] {
        let existing: [String]
        if value == nil || value is NSNull { existing = [] }
        else if let sequence = value as? String { existing = [sequence] }
        else if let sequences = value as? [String] { existing = sequences }
        else { throw StoryModelWireError.stops }
        var seen = Set<Data>()
        return (existing + configured).filter { !$0.isEmpty && seen.insert(Data($0.utf8)).inserted }
    }

    static func stopSequences(in body: Data, for kind: StoryModelProtocol) -> [String] {
        guard kind != .chat, let root = (try? JSONSerialization.jsonObject(with: body)) as? Object else { return [] }
        let value = kind == .gemini ? (root["generationConfig"] as? Object)?["stopSequences"] : root["stop"]
        return (try? sequences(value, adding: [])) ?? []
    }
}

public extension StoryGenerationDraft {
    var modelProtocolSettings: StoryModelProtocolSettings { configuration.runtime.protocolSettings }
    var modelRequestJSON: String { String(decoding: body, as: UTF8.self) }
    var modelRequestBytes: Int { body.count }
}

public extension StoryModelVault {
    /// For display only. Preserve the path so two tenants of one provider can be distinguished.
    static func displayEndpoint(_ raw: String) -> String {
        guard var parts = URLComponents(string: raw), let scheme = parts.scheme,
              ["http", "https"].contains(scheme.lowercased()), parts.host != nil else { return "地址无效" }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        parts.query = nil
        return parts.string ?? "地址无效"
    }
}
