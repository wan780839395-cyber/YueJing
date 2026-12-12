import Foundation

/// User-facing toggles for SillyTavern-compatible script runtime openness.
/// Both bridge capabilities default to enabled so plugin hooks, sub-APIs, and external resources
/// behave like SillyTavern out of the box while still allowing one-tap fallback to pure direct transport.
public enum StoryPluginBridgeSettings {
    public static let virtualFetchBridgeEnabledKey = "story.plugin.virtualFetchBridgeEnabled"
    public static let allowExternalNetworkKey = "story.plugin.allowExternalNetwork"
    public static let bypassVirtualBridgeKey = "story.plugin.bypassVirtualBridge"

    public static func isVirtualFetchBridgeEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: virtualFetchBridgeEnabledKey) == nil { return true }
        return defaults.bool(forKey: virtualFetchBridgeEnabledKey)
    }

    public static func setVirtualFetchBridgeEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: virtualFetchBridgeEnabledKey)
    }

    public static func allowsExternalNetwork(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: allowExternalNetworkKey) == nil { return true }
        return defaults.bool(forKey: allowExternalNetworkKey)
    }

    public static func setAllowExternalNetwork(_ allowed: Bool, defaults: UserDefaults = .standard) {
        defaults.set(allowed, forKey: allowExternalNetworkKey)
    }

    public static func isBypassActive(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: bypassVirtualBridgeKey)
    }

    public static func setBypassActive(_ bypass: Bool, defaults: UserDefaults = .standard) {
        defaults.set(bypass, forKey: bypassVirtualBridgeKey)
    }

    public static func isVirtualFetchBridgeActive(defaults: UserDefaults = .standard) -> Bool {
        isVirtualFetchBridgeEnabled(defaults: defaults) && !isBypassActive(defaults: defaults)
    }
}

public struct StoryToolCoordinationResult: Sendable, Equatable {
    public let mergedBody: Data
    public let disablesNativeToolLoop: Bool
    public let nativeToolsPreserved: Bool
    public let conflictNotice: String?
}

/// Reconciles YueJing's native `tools` declarations with request payload edits made by a plugin's
/// `window.fetch` hook: preserves native `tools` by default, and yields gracefully with diagnostics
/// when a plugin injects or overrides its own foreign tool wrapper shell.
public enum StoryToolCoordinationGuard {
    private static let disallowedCredentialKeys: Set<String> = [
        "api_key", "custom_url", "reverse_proxy", "proxy_password", "custom_include_headers"
    ]

    private static let virtualMetadataKeys: Set<String> = [
        "type", "chat_completion_source", "custom_prompt_post_processing", "stream_openai",
        "group_names", "char_name", "user_name"
    ]

    /// Decorate only the copy seen by the virtual ST fetch hook, never the confirmed wire body.
    public static func prepareVirtualPluginRequestBody(
        _ originalBody: Data,
        generationType: StoryGenerationType = .normal,
        chatCompletionSource: String = "custom"
    ) -> Data {
        guard var body = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any] else {
            return originalBody
        }
        if body["type"] == nil { body["type"] = generationType.rawValue }
        if body["chat_completion_source"] == nil {
            let source = chatCompletionSource.trimmingCharacters(in: .whitespacesAndNewlines)
            body["chat_completion_source"] = source.isEmpty ? "custom" : source
        }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? originalBody
    }

    public static func nativeToolNames(fromBody body: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let tools = root["tools"] as? [[String: Any]] else {
            return []
        }
        return Set(tools.compactMap { toolName(in: $0) })
    }

    public static func reconcile(
        originalBody: Data,
        pluginBody: Data,
        nativeToolNames: Set<String>
    ) -> StoryToolCoordinationResult {
        // Even a malformed original must not let an unfiltered plugin payload reach the network.
        let originalObj = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any] ?? [:]
        guard var merged = (try? JSONSerialization.jsonObject(with: pluginBody)) as? [String: Any] else {
            return StoryToolCoordinationResult(
                mergedBody: originalBody,
                disablesNativeToolLoop: false,
                nativeToolsPreserved: !nativeToolNames.isEmpty,
                conflictNotice: "插件修改的请求体不是有效 JSON，已自动回退原始请求。"
            )
        }

        for blocked in disallowedCredentialKeys {
            merged.removeValue(forKey: blocked)
        }
        // Strip only top-level ST additions. An explicitly configured vendor field wins on collision.
        for key in virtualMetadataKeys {
            merged[key] = originalObj[key]
        }
        if (merged["messages"] as? [[String: Any]])?.isEmpty != false,
           let origMessages = originalObj["messages"] {
            merged["messages"] = origMessages
        }
        if (merged["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           let origModel = originalObj["model"] {
            merged["model"] = origModel
        }

        let pluginTools = merged["tools"] as? [[String: Any]]
        let pluginToolNames = Set((pluginTools ?? []).compactMap { toolName(in: $0) })
        let foreignToolNames = pluginToolNames.subtracting(nativeToolNames).sorted()
        let forcedChoiceName = forcedFunctionName(in: merged["tool_choice"])
        let choiceIsForeign = forcedChoiceName.map { !nativeToolNames.contains($0) } ?? false

        var disablesNativeLoop = false
        var nativePreserved = !nativeToolNames.isEmpty
        var notice: String?

        if !nativeToolNames.isEmpty {
            if !foreignToolNames.isEmpty || choiceIsForeign {
                disablesNativeLoop = true
                nativePreserved = false
                let namesText = (foreignToolNames.isEmpty ? forcedChoiceName.map { [$0] } ?? [] : foreignToolNames)
                    .prefix(4)
                    .joined(separator: "、")
                notice = "检测到插件注入了自有工具外壳（\(namesText)），本轮已自动避让原生工具循环。"
            } else if pluginTools == nil || pluginTools?.isEmpty == true {
                if let choice = merged["tool_choice"] as? String, choice == "none" {
                    disablesNativeLoop = true
                    nativePreserved = false
                    notice = "检测到插件将 tool_choice 设为 none，本轮已自动避让原生工具调用。"
                } else {
                    if let origTools = originalObj["tools"] {
                        merged["tools"] = origTools
                    }
                    if merged["tool_choice"] == nil, let origChoice = originalObj["tool_choice"] {
                        merged["tool_choice"] = origChoice
                    }
                    nativePreserved = true
                }
            }
        } else if !foreignToolNames.isEmpty || forcedChoiceName != nil {
            disablesNativeLoop = true
            nativePreserved = false
        }

        let finalData = (try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])) ?? originalBody
        return StoryToolCoordinationResult(
            mergedBody: finalData,
            disablesNativeToolLoop: disablesNativeLoop,
            nativeToolsPreserved: nativePreserved,
            conflictNotice: notice
        )
    }

    private static func toolName(in entry: [String: Any]) -> String? {
        if let fn = entry["function"] as? [String: Any],
           let name = fn["name"] as? String, !name.isEmpty {
            return name
        }
        if let name = entry["name"] as? String, !name.isEmpty {
            return name
        }
        return nil
    }

    private static func forcedFunctionName(in choice: Any?) -> String? {
        guard let dict = choice as? [String: Any],
              let fn = dict["function"] as? [String: Any],
              let name = fn["name"] as? String, !name.isEmpty else {
            return nil
        }
        return name
    }
}

/// Decodes raw SSE / JSON / plugin-transformed text returned by the virtual `/api/backends/...` bridge
/// using YueJing's canonical `StoryModelSSEParser` first, with safe plain-JSON / text fallbacks.
public enum StoryVirtualResponseParser {
    public struct ParsedCall: Sendable, Equatable {
        public let id: String
        public let name: String
        public let arguments: String
    }

    public struct Outcome: Sendable, Equatable {
        public let text: String
        public let toolCalls: [ParsedCall]
    }

    public static func parse(
        rawBody: String,
        contentType: String?,
        allowsTools: Bool
    ) -> Outcome? {
        guard let result = try? validatedResponse(rawBody: rawBody, contentType: contentType, allowsTools: allowsTools) else { return nil }
        // Keep the optional plugin-facing adapter's legacy reasoning envelope.
        let text = result.text.replacingOccurrences(of: "<thinking>\n", with: "<think>\n")
            .replacingOccurrences(of: "\n</thinking>\n\n", with: "\n</think>\n")
        return Outcome(text: text, toolCalls: result.toolCalls)
    }

    public static func isEventStream(_ text: String, contentType: String?) -> Bool {
        if contentType?.lowercased().hasPrefix("text/event-stream") == true { return true }
        return text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .contains { $0.hasPrefix("data:") || $0.hasPrefix("\u{feff}data:") }
    }

    /// Protocol failures are terminal. Only a separate plugin envelope may use permissive extraction.
    public static func validatedResponse(
        rawBody: String, contentType: String?, allowsTools: Bool
    ) throws -> Outcome {
        guard rawBody.utf8.count <= StoryModelSSEParser.maxBytes else { throw StoryModelTransportError.responseTooLarge }
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoryModelTransportError.empty }
        let stream = isEventStream(rawBody, contentType: contentType)
        if !stream {
            guard trimmed.hasPrefix("{") else { return Outcome(text: rawBody, toolCalls: []) }
            guard let root = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
                throw StoryModelTransportError.malformed
            }
            let choices = root["choices"] as? [[String: Any]]
            let choice = choices?.first
            let message = choice?["message"] as? [String: Any]
            // Some plugins synthesize a standalone JSON message with no finish_reason.
            let standalone = choices?.count == 1 && choice?["finish_reason"] == nil && choice?["delta"] == nil
                && message?["tool_calls"] == nil && message?["function_call"] == nil && message?["refusal"] == nil
            if root["error"] == nil, root["choices"] == nil || standalone,
               let text = extractTextFromJSON(root), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Outcome(text: text, toolCalls: [])
            }
        }
        var parser = StoryModelSSEParser(format: stream ? .stream : .json, allowsTools: allowsTools)
        for byte in rawBody.utf8 { _ = try parser.feed(byte) }
        if stream, !parser.hasTerminalStop {
            // Some proxies close after a single line ending on the final data: [DONE].
            // Supply only the missing SSE separator, never synthesize a terminal event.
            _ = try parser.feed(10)
            _ = try parser.feed(10)
        }
        let reply = try parser.finishReply()
        let calls = reply.calls.map { ParsedCall(id: $0.id, name: $0.name, arguments: $0.arguments) }
        return Outcome(text: reply.text, toolCalls: calls)
    }

    private static func extractTextFromJSON(_ root: [String: Any]) -> String? {
        if let choices = root["choices"] as? [[String: Any]], let first = choices.first {
            if let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
                if let reasoning, !reasoning.isEmpty {
                    return "<think>\n\(reasoning)\n</think>\n\(content)"
                }
                return content
            }
            if let text = first["text"] as? String { return text }
        }
        if let content = root["content"] as? [[String: Any]] {
            let texts = content.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined() }
        }
        if let candidates = root["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined() }
        }
        if let content = root["content"] as? String { return content }
        if let reply = root["reply"] as? String { return reply }
        return nil
    }
}

public struct StoryVirtualGenerationResult: Sendable {
    public let text: String
    public let rawCalls: [StoryVirtualResponseParser.ParsedCall]
    public let disablesNativeToolLoop: Bool
    public let conflictNotice: String?
    public let reconciledBody: Data?

    public init(
        text: String,
        rawCalls: [StoryVirtualResponseParser.ParsedCall] = [],
        disablesNativeToolLoop: Bool = false,
        conflictNotice: String? = nil,
        reconciledBody: Data? = nil
    ) {
        self.reconciledBody = reconciledBody
        self.text = text
        self.rawCalls = rawCalls
        self.disablesNativeToolLoop = disablesNativeToolLoop
        self.conflictNotice = conflictNotice
    }
}

/// App-level bridge seam registered by the active UI runtime so `StoryGeneration` can
/// pass prepared payloads through an open ST-Host `window.fetch` hook without leaking credentials
/// into WebKit or adding a WebKit dependency inside `ReaderDomainTests`.
public final class StoryVirtualGenerationBridge: @unchecked Sendable {
    public static let shared = StoryVirtualGenerationBridge()

    public typealias Executor = @Sendable (
        _ sessionID: UUID,
        _ configuration: StoryModelConfiguration,
        _ body: Data,
        _ nativeToolNames: Set<String>,
        _ requireDirectApproval: Bool,
        _ onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult?

    public typealias TurnExecutor = @Sendable (
        _ sessionID: UUID,
        _ configuration: StoryModelConfiguration,
        _ body: Data,
        _ generationType: StoryGenerationType,
        _ nativeToolNames: Set<String>,
        _ requireDirectApproval: Bool,
        _ onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult?

    private let lock = NSLock()
    private var registeredExecutor: TurnExecutor?

    public func register(_ executor: @escaping Executor) {
        registerTurnExecutor { sessionID, configuration, body, _, names, approval, partial in
            try await executor(sessionID, configuration, body, names, approval, partial)
        }
    }

    public func registerTurnExecutor(_ executor: @escaping TurnExecutor) {
        lock.withLock { registeredExecutor = executor }
    }

    public func clear() {
        lock.withLock { registeredExecutor = nil }
    }

    func executeIfRegistered(
        sessionID: UUID,
        configuration: StoryModelConfiguration,
        body: Data,
        generationType: StoryGenerationType = .normal,
        nativeToolNames: Set<String>,
        requireDirectApproval: Bool,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult? {
        let executor = lock.withLock { registeredExecutor }
        guard let executor else { return nil }
        return try await executor(sessionID, configuration, body, generationType, nativeToolNames, requireDirectApproval, onPartial)
    }
}
