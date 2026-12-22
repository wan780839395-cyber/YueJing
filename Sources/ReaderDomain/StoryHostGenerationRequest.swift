import CoreFoundation
import Foundation

/// A standalone text request has no authority to select credentials. Its
/// optional target is only an assertion about the profile chosen by the host.
public struct StoryHostGenerationRequest: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case messages, parameters, target, disabled, effort

        public var errorDescription: String? {
            switch self {
            case .messages: "仅支持按顺序提供的系统、玩家与助手文本消息。"
            case .parameters: "独立生成参数不受支持或格式有误，请检查数字、输出长度和停词。"
            case .target: "脚本指定的模型或地址与已绑定的本机配置不一致。"
            case .disabled: "当前未允许扩展指定模型地址。"
            case .effort: "当前模型协议无法表达脚本指定的推理强度。"
            }
        }
    }

    public let taskID: String
    public let scope: String
    private let messages: [[String: String]]
    private let prompt: String
    private let systemPrompt: String?
    private let parameters: Data
    private let customURL: String?
    private let customModel: String?
    private let binding: [String: String]?
    private let textCompletion: Bool
    public var checksBinding: Bool { binding != nil }

    /// Only identifiers already local to this page and the protocol are
    /// projected. Neither a profile ID nor a model name selects an account.
    public static func modelBinding(for configuration: StoryModelConfiguration?) -> [String: String]? {
        guard let configuration else { return nil }
        var result = ["kind": configuration.runtime.protocolSettings.kind.rawValue, "model": configuration.model]
        result["id"] = configuration.assignedProfileID?.uuidString
        result["revision"] = configuration.assignedProfileRevision?.uuidString
        return result
    }

    /// A legacy page may omit its model assertion. The endpoint permission
    /// and the native account the user reviewed still have to be current.
    public func recheckBinding(approved: StoryModelConfiguration, current: StoryModelConfiguration,
                               allowCustomEndpoint: Bool = false) throws {
        try checkEndpoint(for: current, allowCustomEndpoint: allowCustomEndpoint)
        if let binding, binding != Self.modelBinding(for: current) { throw Failure.target }
        try Self.checkApprovedConfiguration(approved, current: current)
    }

    public static func checkApprovedConfiguration(_ approved: StoryModelConfiguration,
                                                  current: StoryModelConfiguration) throws {
        guard approved == current,
              approved.credentialScope == current.credentialScope,
              approved.embeddingBindingID == current.embeddingBindingID else { throw Failure.target }
    }

    private func checkEndpoint(for configuration: StoryModelConfiguration, allowCustomEndpoint: Bool) throws {
        guard let customURL else { return }
        guard allowCustomEndpoint else { throw Failure.disabled }
        guard Self.matches(customURL, configuration: configuration) else { throw Failure.target }
    }

    public init(_ message: [String: Any]) throws {
        guard Set(message.keys).isSubset(of: ["type", "callId", "pageID", "taskID", "scope", "prompt",
                                            "systemPrompt", "messages", "parameters", "customAPI",
                                            "modelBinding", "textCompletion"]) else {
            throw Failure.parameters
        }
        if let raw = message["modelBinding"] {
            guard let value = raw as? [String: String], let kind = value["kind"],
                  StoryModelProtocol(rawValue: kind) != nil, value["model"]?.isEmpty == false,
                  value["revision"] == nil || value["id"] != nil,
                  Set(value.keys).isSubset(of: ["kind", "model", "id", "revision"]) else { throw Failure.target }
            binding = value
        } else { binding = nil }
        if let raw = message["textCompletion"] {
            guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw Failure.parameters }
            textCompletion = flag.boolValue
        } else { textCompletion = false }
        func optionalString(_ key: String) throws -> String? {
            guard let value = message[key], !(value is NSNull) else { return nil }
            guard let string = value as? String else { throw Failure.messages }
            return string
        }
        taskID = try optionalString("taskID") ?? ""
        scope = try optionalString("scope") ?? "preset"
        prompt = try optionalString("prompt") ?? ""
        systemPrompt = try optionalString("systemPrompt")
        if let value = message["messages"], !(value is NSNull) {
            guard let rows = value as? [[String: Any]] else { throw Failure.messages }
            messages = try rows.map { row in
                guard Set(row.keys).isSubset(of: ["role", "content"]),
                      let role = row["role"] as? String, ["system", "user", "assistant"].contains(role),
                      let text = row["content"] as? String else { throw Failure.messages }
                return ["role": role, "content": text]
            }
        } else { messages = [] }
        guard !messages.isEmpty || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.messages
        }
        if textCompletion {
            guard binding?["kind"] == StoryModelProtocol.text.rawValue else { throw Failure.target }
            guard messages.isEmpty, systemPrompt == nil else { throw Failure.messages }
        }
        if let value = message["customAPI"], !(value is NSNull) {
            guard let custom = value as? [String: Any],
                  Set(custom.keys).isSubset(of: ["apiurl", "url", "custom_url", "reverse_proxy", "model", "proxy_password"]),
                  let url = try Self.assertedEndpoint(custom),
                  custom["model"] == nil || custom["model"] is String else { throw Failure.target }
            customURL = url
            customModel = custom["model"] as? String
        } else {
            customURL = nil
            customModel = nil
        }
        guard let supplied = (message["parameters"] ?? [String: Any]()) as? [String: Any] else { throw Failure.parameters }
        parameters = try JSONSerialization.data(withJSONObject: Self.checkedParameters(supplied), options: .sortedKeys)
    }

    static func assertedEndpoint(_ object: [String: Any]) throws -> String? {
        guard object["proxy_password"] == nil || object["proxy_password"] as? String == "" else { throw Failure.target }
        var target: String?
        for key in ["apiurl", "url", "custom_url", "reverse_proxy"] {
            guard let raw = object[key] else { continue }
            guard let url = raw as? String, !url.isEmpty,
                  target.map({ $0.utf8.elementsEqual(url.utf8) }) ?? true else { throw Failure.target }
            target = url
        }
        return target
    }

    static func checkedParameters(_ supplied: [String: Any]) throws -> [String: Any] {
        guard supplied["max_tokens"] == nil || supplied["max_completion_tokens"] == nil else {
            throw Failure.parameters
        }
        var fields: [String: Any] = [:]
        for (key, value) in supplied {
            switch key {
            case "model", "reasoning_effort":
                guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Failure.parameters
                }
                fields[key] = text
            case "max_tokens", "max_completion_tokens", "top_k", "seed":
                guard let number = Self.number(value), let count = Int(exactly: number.doubleValue),
                      number.compare(NSNumber(value: count)) == .orderedSame,
                      key == "top_k" || key == "seed" || count > 0 else { throw Failure.parameters }
                fields[key] = count
            case let key where StoryPresetSampling.supports(key):
                guard let number = Self.number(value) else { throw Failure.parameters }
                fields[key] = number
            case "stop":
                if let text = value as? String, !text.isEmpty { fields[key] = text }
                else if let strings = value as? [String], strings.allSatisfy({ !$0.isEmpty }) { fields[key] = strings }
                else { throw Failure.parameters }
            default: throw Failure.parameters
            }
        }
        return fields
    }

    static func number(_ value: Any) -> NSNumber? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n
    }

    static func matches(_ raw: String, configuration: StoryModelConfiguration) -> Bool {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["/proxy/", "https://localhost/proxy/", "http://localhost/proxy/"] where candidate.hasPrefix(prefix) {
            let value = String(candidate.dropFirst(prefix.count))
            candidate = value.removingPercentEncoding ?? value
            break
        }
        let endpoint = configuration.endpoint.absoluteString
        guard candidate.hasPrefix("https://") || candidate.hasPrefix("http://") else { return false }
        // Accept base forms only. A different explicit model, method or path
        // must not be rewritten by the model editor's normalization rules.
        guard let components = URLComponents(string: candidate), components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return false }
        if candidate.utf8.elementsEqual(endpoint.utf8) { return true }
        if configuration.runtime.protocolSettings.kind == .chat {
            // Some gateways use a user-selected base path without /v1.
            let base = candidate.hasSuffix("/") ? String(candidate.dropLast()) : candidate
            if (base + "/chat/completions").utf8.elementsEqual(endpoint.utf8) { return true }
        }
        let path = components.percentEncodedPath
        let base = path.hasSuffix("/") ? String(path.dropLast()) : path
        let kind = configuration.runtime.protocolSettings.kind
        let suffixes = kind == .gemini ? ["/v1beta", "/v1alpha", "/v1"] : ["/v1"]
        guard base.isEmpty || suffixes.contains(where: { base.hasSuffix($0) }),
              let normalized = StoryModelVault.normalizedEndpoint(candidate, kind: kind, model: configuration.model,
                  streamEnabled: configuration.runtime.streamEnabled) else { return false }
        return normalized.utf8.elementsEqual(endpoint.utf8)
    }

    public func body(for configuration: StoryModelConfiguration, allowCustomEndpoint: Bool) throws -> Data {
        if let binding {
            guard binding == Self.modelBinding(for: configuration),
                  binding["model"]?.utf8.elementsEqual(configuration.model.utf8) == true else { throw Failure.target }
        }
        try checkEndpoint(for: configuration, allowCustomEndpoint: allowCustomEndpoint)
        guard var fields = try JSONSerialization.jsonObject(with: parameters) as? [String: Any] else {
            throw Failure.parameters
        }
        for model in [fields["model"] as? String, customModel].compactMap({ $0 }) {
            guard model.utf8.elementsEqual(configuration.model.utf8) else { throw Failure.target }
        }
        if fields["reasoning_effort"] != nil, configuration.runtime.protocolSettings.kind == .gemini {
            throw Failure.effort
        }
        var rows = messages
        if rows.isEmpty { rows.append(["role": "user", "content": prompt]) }
        if let systemPrompt, !systemPrompt.isEmpty { rows.insert(["role": "system", "content": systemPrompt], at: 0) }
        fields["messages"] = rows
        fields["model"] = configuration.model
        fields["stream"] = configuration.runtime.streamEnabled
        let input = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        guard input.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        if textCompletion {
            // This prompt already includes the caller's exact instruct format.
            // Use the normal converter for stops, output length and wire checks.
            let settings = configuration.runtime.protocolSettings
            guard settings.kind == .text, settings.issue == nil else { throw Failure.target }
            var literal = configuration
            literal.runtime.protocolSettings.template = .custom
            literal.runtime.protocolSettings.stopSequences = settings.stops
            literal.runtime.protocolSettings.includeTemplateStops = false
            literal.runtime.protocolSettings.lineFormat = "{{content}}"
            literal.runtime.protocolSettings.responsePrefix = ""
            return try StoryModelWire.encode(configuration: literal, body: input)
        }
        return try StoryTavernWireAdapter(configuration: configuration, chat: input).body
    }

    /// The review transport must receive the final bytes, including prompt
    /// templating or native protocol conversion, before it asks for consent.
    public func perform(service: LibraryService, sessionID: UUID, transport: StoryModelTransport,
                        allowCustomEndpoint: Bool) async throws -> String {
        try Task.checkCancellation()
        let config = transport.configuration
        return try await StoryRequestMeasure.run(sessionID: sessionID, role: .script,
                                                  kind: config.runtime.protocolSettings.kind) {
            try await performReviewed(service: service, sessionID: sessionID, transport: transport,
                                      allowCustomEndpoint: allowCustomEndpoint)
        }
    }

    private func performReviewed(service: LibraryService, sessionID: UUID, transport: StoryModelTransport,
                                 allowCustomEndpoint: Bool) async throws -> String {
        let config = transport.configuration
        let wire = try body(for: config, allowCustomEndpoint: allowCustomEndpoint)
        try Task.checkCancellation()
        if messages.isEmpty {
            // Keep the existing live-session and prompt checks for string calls.
            let reviewed = StoryModelTransport(configuration: config) { selected, _ in
                guard selected == config else { throw Failure.target }
                return try await transport.fetch(selected, wire)
            }
            return try await service.runStoryHostRawGeneration(sessionID: sessionID, prompt: prompt,
                systemPrompt: systemPrompt, transport: reviewed)
        }
        let output = try await transport.fetch(config, wire)
        try Task.checkCancellation()
        return output
    }
}
