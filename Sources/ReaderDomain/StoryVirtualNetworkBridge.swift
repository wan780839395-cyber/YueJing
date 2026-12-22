import CoreFoundation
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

/// No user text, endpoint, identity, parameter values or fingerprints leave the comparison.
public struct StoryPluginNetworkReceipt: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case hookDetected, enteredBackendBridge, bodyModified, bodyUnchanged
        case responseReceived, responseParsed, fallbackOrFailed
    }
    public struct Comparison: Codable, Equatable, Sendable {
        public let messagesBefore: Int?
        public let messagesAfter: Int?
        public let netTextCharsDelta: Int?
        public let bodyChanged: Bool
        public let parametersChanged: Bool
    }
    public let stages: [Stage]
    public let comparison: Comparison?
    /// A one-based index local to this turn. Nil denotes a turn-wide observation only.
    public let attempt: Int?

    public init(stages: [Stage], comparison: Comparison? = nil, attempt: Int? = nil) {
        self.stages = stages
        self.comparison = comparison
        self.attempt = attempt
    }
}

public struct StoryToolCoordinationResult: Sendable, Equatable {
    public let comparison: StoryPluginNetworkReceipt.Comparison?
    public let mergedBody: Data
    public let disablesNativeToolLoop: Bool
    public let nativeToolsPreserved: Bool
    public let conflictNotice: String?
}

/// The two chat-completion function formats have different declaration,
/// selection, assistant and result shapes. Never infer an execution grant from
/// a response. Check the entire batch before running the first handler.
struct StoryChatToolWire {
    typealias Object = [String: Any]
    let legacy: Bool
    let declared: [Object]?
    let choice: Any?

    static func isMixed(_ root: Object) -> Bool {
        (root["tools"] != nil || root["tool_choice"] != nil)
            && (root["functions"] != nil || root["function_call"] != nil)
    }

    init(_ root: Object) throws {
        guard !Self.isMixed(root) else { throw StoryModelTransportError.unsupportedTools }
        let old = root["functions"] != nil || root["function_call"] != nil
        legacy = old
        choice = root[old ? "function_call" : "tool_choice"]
        if let list = root[old ? "functions" : "tools"] {
            guard let entries = list as? [Object] else { throw StoryModelTransportError.unsupportedTools }
            var names = Set<String>()
            declared = try entries.map { entry in
                guard old || entry["type"] == nil || entry["type"] as? String == "function",
                      let fn = old ? Optional(entry) : (entry["function"] as? Object),
                      let name = fn["name"] as? String, !name.isEmpty, names.insert(name).inserted
                else { throw StoryModelTransportError.unsupportedTools }
                return fn
            }
        } else {
            declared = nil
        }
    }

    @discardableResult
    func check(_ calls: [StoryToolCall], requireDeclarations: Bool) throws -> [String: Object] {
        guard let first = calls.first, !first.legacy || calls.count == 1,
              !legacy || first.legacy,
              (!requireDeclarations && !first.legacy) || declared != nil,
              Set(calls.map(\.id)).count == calls.count else { throw StoryModelTransportError.unsupportedTools }
        var forced: String?
        if let choice {
            if let mode = choice as? String {
                guard mode == "auto" || (!legacy && mode == "required") else {
                    throw StoryModelTransportError.unsupportedTools
                }
            } else {
                guard let entry = choice as? Object,
                      legacy || entry["type"] == nil || entry["type"] as? String == "function",
                      let fn = legacy ? Optional(entry) : (entry["function"] as? Object),
                      let name = fn["name"] as? String, !name.isEmpty
                else { throw StoryModelTransportError.unsupportedTools }
                forced = name
            }
        }
        var definitions: [String: Object] = [:]
        for definition in declared ?? [] {
            if let name = definition["name"] as? String { definitions[name] = definition }
        }
        var arguments: [String: Object] = [:]
        for call in calls {
            guard call.legacy == first.legacy, !call.id.isEmpty, !call.name.isEmpty,
                  declared == nil || definitions[call.name] != nil, forced == nil || forced == call.name else {
                throw StoryModelTransportError.unsupportedTools
            }
            guard let args = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? Object else {
                throw StoryModelTransportError.malformed
            }
            guard StoryToolArgumentSchema.accepts(args, schema: definitions[call.name]?["parameters"]) else {
                throw StoryModelTransportError.unsupportedTools
            }
            arguments[call.id] = args
        }
        return arguments
    }
}

/// Reconciles YueJing's native `tools` declarations with request payload edits made by a plugin's
/// `window.fetch` hook. The summary is for display. Only StoryTurnToolPolicy
/// may decide who can handle the calls actually present in a reply.
public enum StoryToolCoordinationGuard {
    public enum ModelApproval: Sendable, Equatable {
        case script, additional, changedModel, multipleCandidates
    }

    /// The user's send covers one backend dispatch to the configured model. Reserve its
    /// attempt slot before suspending so simultaneous fetches cannot both use that approval.
    public static func approvalForBackendFetch(previousAttempts: Int, originalBody: Data,
                                               mergedBody: Data, configuredModel: String) -> ModelApproval? {
        guard previousAttempts == 0 else { return .additional }
        guard let original = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any],
              let merged = (try? JSONSerialization.jsonObject(with: mergedBody)) as? [String: Any] else {
            return .script
        }
        if let model = merged["model"], (model as? String) != configuredModel { return .changedModel }
        func expanded(_ before: [String: Any], _ after: [String: Any]) -> Bool {
            for key in ["n", "best_of", "candidateCount", "candidate_count"] {
                guard let value = after[key], !sameJSON(before[key], value) else { continue }
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue <= ((before[key] as? NSNumber)?.doubleValue ?? 1) else { return true }
            }
            return false
        }
        if expanded(original, merged) { return .multipleCandidates }
        for key in ["generationConfig", "generation_config"] {
            if let after = merged[key] as? [String: Any],
               expanded(original[key] as? [String: Any] ?? [:], after) { return .multipleCandidates }
        }
        return nil
    }

    private static let disallowedCredentialKeys: Set<String> = [
        "api_key", "custom_url", "reverse_proxy", "proxy_password", "custom_include_headers",
        "authorization", "api-key", "x-api-key", "headers", "access_token", "token", "password", "endpoint", "url",
        "base_url", "api_url", "api_base", "api_token", "proxy_url", "proxy_authorization", "auth_token",
        "cookie", "credentials", "custom_headers", "extra_headers"
    ]
    private static let normalizedCredentialKeys = Set(disallowedCredentialKeys.map(normalizedKey))
    private static func normalizedKey(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    /// Only transport metadata is filtered. Nested tool schemas may legitimately declare
    /// arguments called url, token, or password and are not connection settings.
    private static func removingTransportSettings(_ body: [String: Any]) -> [String: Any] {
        var safe = body.filter { !normalizedCredentialKeys.contains(normalizedKey($0.key)) }
        for (key, value) in body where ["customapi", "api", "connection", "settings", "proxy", "provider", "transport"]
            .contains(normalizedKey(key)) {
            if let object = value as? [String: Any] { safe[key] = removingTransportSettings(object) }
        }
        return safe
    }

    private static let virtualMetadataKeys: Set<String> = [
        "type", "chat_completion_source", "custom_prompt_post_processing", "stream_openai",
        "group_names", "char_name", "user_name"
    ]

    public static func compareRequestBodies(originalBody: Data, mergedBody: Data) -> StoryPluginNetworkReceipt.Comparison? {
        guard let before = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any],
              let after = (try? JSONSerialization.jsonObject(with: mergedBody)) as? [String: Any] else { return nil }
        return compare(before, after)
    }

    private static func compare(_ original: [String: Any], _ merged: [String: Any]) -> StoryPluginNetworkReceipt.Comparison {
        func parameters(_ object: [String: Any]) -> [String: Any] {
            removingTransportSettings(object).filter { $0.key != "messages" && !virtualMetadataKeys.contains($0.key.lowercased()) }
        }
        func textCount(_ messages: [[String: Any]]?) -> Int? {
            guard let messages else { return nil }
            var count = 0
            for message in messages {
                guard let content = message["content"], !(content is NSNull) else { continue }
                if let text = content as? String { count += text.count; continue }
                guard let parts = content as? [[String: Any]] else { return nil }
                for part in parts {
                    guard let type = part["type"] as? String else { return nil }
                    if type == "text" || type == "input_text" || type == "output_text" {
                        guard let text = part["text"] as? String else { return nil }
                        count += text.count
                    }
                }
            }
            return count
        }
        let before = original["messages"] as? [[String: Any]]
        let after = merged["messages"] as? [[String: Any]]
        let delta = textCount(before).flatMap { prior in textCount(after).map { $0 - prior } }
        let changed = !sameJSON(parameters(original), parameters(merged))
        return .init(messagesBefore: before?.count, messagesAfter: after?.count, netTextCharsDelta: delta,
                     bodyChanged: changed || !sameJSON(original["messages"], merged["messages"]), parametersChanged: changed)
    }

    /// Compare JSON values, not serialized bytes. Dictionary order is immaterial; array order isn't.
    private static func sameJSON(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil), (is NSNull, is NSNull): return true
        case let (a as String, b as String): return a == b
        case let (a as NSNumber, b as NSNumber):
            return (CFGetTypeID(a) == CFBooleanGetTypeID()) == (CFGetTypeID(b) == CFBooleanGetTypeID()) && a == b
        case let (a as [String: Any], b as [String: Any]):
            return a.count == b.count && a.allSatisfy { sameJSON($0.value, b[$0.key]) }
        case let (a as [Any], b as [Any]):
            return a.count == b.count && zip(a, b).allSatisfy { sameJSON($0.0, $0.1) }
        default: return false
        }
    }

    /// The next request's local working copy must not replicate opaque
    /// thought signatures into processor state. Reattach only to the same
    /// unchanged assistant invocation in the same model's wire request.
    private static func projectingToolSignatures(in body: inout [String: Any], from original: [String: Any]? = nil) {
        typealias Object = [String: Any]
        guard var messages = body["messages"] as? [Object] else { return }
        let prior = original?["messages"] as? [Object] ?? []
        let sameModel: Bool
        if let name = body["model"] as? String, let source = original?["model"] as? String {
            sameModel = name.utf8.elementsEqual(source.utf8)
        } else { sameModel = false }
        func withoutSignature(_ call: Object) -> Object {
            var value = call
            guard var extra = call["extra_content"] as? Object, var google = extra["google"] as? Object,
                  google.removeValue(forKey: "thought_signature") != nil else { return call }
            extra["google"] = google.isEmpty ? nil : google
            value["extra_content"] = extra.isEmpty ? nil : extra
            return value
        }
        for i in messages.indices {
            guard let calls = messages[i]["tool_calls"] as? [Object] else { continue }
            messages[i]["tool_calls"] = calls.map(withoutSignature)
            guard sameModel, prior.indices.contains(i), prior[i]["role"] as? String == "assistant",
                  let frozen = prior[i]["tool_calls"] as? [Object] else { continue }
            var projected = prior[i]
            projected["tool_calls"] = frozen.map(withoutSignature)
            guard let expected = try? JSONSerialization.data(withJSONObject: projected, options: .sortedKeys),
                  let current = try? JSONSerialization.data(withJSONObject: messages[i], options: .sortedKeys),
                  expected == current else { continue }
            messages[i]["tool_calls"] = frozen
        }
        body["messages"] = messages
    }

    /// Decorate only the copy seen by the virtual ST fetch hook, never the confirmed wire body.
    public static func prepareVirtualPluginRequestBody(
        _ originalBody: Data,
        generationType: StoryGenerationType = .normal,
        chatCompletionSource: String = "custom"
    ) -> Data {
        guard let original = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any] else {
            return Data("{}".utf8)
        }
        var body = removingTransportSettings(original)
        projectingToolSignatures(in: &body)
        if body["type"] == nil { body["type"] = generationType.rawValue }
        if body["chat_completion_source"] == nil {
            let source = chatCompletionSource.trimmingCharacters(in: .whitespacesAndNewlines)
            body["chat_completion_source"] = source.isEmpty ? "custom" : source
        }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
    }

    public static func nativeToolNames(fromBody body: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              !StoryChatToolWire.isMixed(root), root["tool_choice"] as? String != "none",
              root["function_call"] as? String != "none",
              let tools = (root["tools"] ?? root["functions"]) as? [[String: Any]] else {
            return []
        }
        return Set(tools.compactMap { toolName(in: $0) })
    }

    public static func validateCalls(_ calls: [StoryVirtualResponseParser.ParsedCall], in body: Data?,
                                     originalBody: Data? = nil) throws {
        _ = try checkedArguments(calls, in: body, originalBody: originalBody)
    }

    static func checkedArguments(_ calls: [StoryVirtualResponseParser.ParsedCall], in body: Data?,
                                 originalBody: Data?) throws -> [String: [String: Any]] {
        guard !calls.isEmpty else { return [:] }
        guard let body, let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw StoryModelTransportError.unsupportedTools
        }
        let batch = calls.map(\.wireCall)
        let checked = try StoryChatToolWire(root).check(batch, requireDeclarations: true)
        if let originalBody, originalBody != body,
           let original = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any] {
            let originalChoice = original["tool_choice"] ?? original["function_call"]
            if originalChoice is [String: Any] || originalChoice as? String == "none" {
                try StoryChatToolWire(original).check(batch, requireDeclarations: true)
            }
        }
        return checked
    }

    public static func reconcile(
        originalBody: Data,
        pluginBody: Data,
        nativeToolNames: Set<String>,
        registeredScriptTools: Set<String> = []
    ) -> StoryToolCoordinationResult {
        // Even a malformed original must not let an unfiltered plugin payload reach the network.
        let original = (try? JSONSerialization.jsonObject(with: originalBody)) as? [String: Any]
        let originalObj = original ?? [:]
        guard var merged = (try? JSONSerialization.jsonObject(with: pluginBody)) as? [String: Any] else {
            return StoryToolCoordinationResult(
                comparison: nil,
                mergedBody: originalBody,
                disablesNativeToolLoop: false,
                nativeToolsPreserved: !nativeToolNames.isEmpty,
                conflictNotice: "插件修改的请求体不是有效 JSON，已自动回退原始请求。"
            )
        }

        merged = removingTransportSettings(merged)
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
        projectingToolSignatures(in: &merged, from: originalObj)

        let legacy = merged["functions"] != nil || merged["function_call"] != nil
        let declarations = legacy ? "functions" : "tools"
        let choiceKey = legacy ? "function_call" : "tool_choice"
        let pluginTools = merged[declarations] as? [[String: Any]]
        let pluginToolNames = Set((pluginTools ?? []).compactMap { toolName(in: $0) })
        let coordinated = nativeToolNames.union(registeredScriptTools)
        let foreignToolNames = pluginToolNames.subtracting(coordinated).sorted()
        let forcedChoiceName = forcedFunctionName(in: merged[choiceKey])
        let choiceIsForeign = forcedChoiceName.map { !coordinated.contains($0) } ?? false
        // A passive extra declaration cannot veto an unrelated live handler.
        let replacedAll = !foreignToolNames.isEmpty && pluginToolNames.isDisjoint(with: coordinated)

        var disablesNativeLoop = false
        var nativePreserved = !nativeToolNames.isEmpty
        var notice: String?

        if StoryChatToolWire.isMixed(merged) {
            disablesNativeLoop = true
            nativePreserved = false
            notice = "请求同时含新旧两种工具格式，已阻止混用。"
        } else if originalObj["tool_choice"] as? String == "none" || originalObj["function_call"] as? String == "none"
                   || merged[choiceKey] as? String == "none" {
            disablesNativeLoop = true
            nativePreserved = false
            merged[choiceKey] = "none"
            notice = "本轮明确关闭了工具调用，未启用原生工具。"
        } else if !nativeToolNames.isEmpty {
            if replacedAll || choiceIsForeign {
                disablesNativeLoop = true
                nativePreserved = false
                let namesText = (foreignToolNames.isEmpty ? forcedChoiceName.map { [$0] } ?? [] : foreignToolNames)
                    .prefix(4)
                    .joined(separator: "、")
                notice = "检测到插件注入了自有工具外壳（\(namesText)），本轮已自动避让原生工具循环。"
            } else if pluginTools?.isEmpty == true {
                // An explicit empty list removes all declarations. Only a
                // missing field may inherit the original when no override exists.
                disablesNativeLoop = true
                nativePreserved = false
            } else if pluginTools == nil, merged[declarations] == nil {
                let originalLegacy = originalObj["functions"] != nil
                if originalLegacy == legacy || (merged[choiceKey] == nil && pluginTools == nil) {
                    let originalKey = originalLegacy ? "functions" : "tools"
                    let originalChoice = originalLegacy ? "function_call" : "tool_choice"
                    merged[originalKey] = originalObj[originalKey]
                    if merged[originalChoice] == nil { merged[originalChoice] = originalObj[originalChoice] }
                } else {
                    disablesNativeLoop = true
                    nativePreserved = false
                }
            } else {
                nativePreserved = nativeToolNames.isSubset(of: pluginToolNames)
            }
        } else if replacedAll || choiceIsForeign {
            disablesNativeLoop = true
            nativePreserved = false
        }

        let finalData = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
        let comparison: StoryPluginNetworkReceipt.Comparison? = finalData == nil ? nil : original.map { compare($0, merged) }
        return StoryToolCoordinationResult(
            comparison: comparison,
            mergedBody: finalData ?? originalBody,
            disablesNativeToolLoop: disablesNativeLoop,
            nativeToolsPreserved: nativePreserved,
            conflictNotice: notice
        )
    }

    /// The second, native round cannot dispatch JavaScript tools. Never advertise
    /// those tools there or replay a call that has already run in the web view.
    public static func nativeFollowUpBody(_ data: Data?, scriptTools: Set<String>) -> Data? {
        guard let data, !scriptTools.isEmpty,
              var body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        for key in ["tools", "functions"] {
            guard let tools = body[key] as? [[String: Any]] else { continue }
            let native = tools.filter { !scriptTools.contains(toolName(in: $0) ?? "") }
            if native.isEmpty { body.removeValue(forKey: key) }
            else { body[key] = native }
        }
        for key in ["tool_choice", "function_call"] {
            if let name = forcedFunctionName(in: body[key]), scriptTools.contains(name) {
                body.removeValue(forKey: key)
            }
        }
        return try? JSONSerialization.data(withJSONObject: body)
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
        guard let dict = choice as? [String: Any] else { return nil }
        return toolName(in: dict)
    }
}

/// Decodes raw SSE / JSON / plugin-transformed text returned by the virtual `/api/backends/...` bridge
/// using YueJing's canonical `StoryModelSSEParser` first, with safe plain-JSON / text fallbacks.
public enum StoryVirtualResponseParser {
    public struct ParsedCall: Sendable, Equatable {
        public let id: String
        public let name: String
        public let arguments: String
        var legacy = false
        var thoughtSignature: String? = nil
        var wireCall: StoryToolCall {
            StoryToolCall(id: id, name: name, arguments: arguments, legacy: legacy, thoughtSignature: thoughtSignature)
        }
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
        // Some gateways buffer the whole answer and leave the SSE header.
        // A complete JSON object cannot itself be an event stream.
        if text.first(where: { !$0.isWhitespace && $0 != "\u{feff}" }) == "{" { return false }
        if contentType?.lowercased().hasPrefix("text/event-stream") == true { return true }
        return text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .contains { $0.hasPrefix("data:") || $0.hasPrefix("\u{feff}data:") }
    }

    // A script may return prose beginning with a wiki link or quoted
    // dialogue. An array payload or an unfinished batch of objects is
    // not a standalone answer, even when another tool also failed.
    static func isArrayPayload(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("[") else { return false }
        let first = trimmed.first(where: { !$0.isWhitespace && $0 != "[" })
        return first == "{" || (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) is [Any]
    }

    /// Protocol failures are terminal. Only a separate plugin envelope may use permissive extraction.
    public static func validatedResponse(
        rawBody: String, contentType: String?, allowsTools: Bool, includeReasoning: Bool = true
    ) throws -> Outcome {
        guard rawBody.utf8.count <= StoryModelSSEParser.maxBytes else { throw StoryModelTransportError.responseTooLarge }
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        guard !trimmed.isEmpty else { throw StoryModelTransportError.empty }
        let stream = isEventStream(rawBody, contentType: contentType)
        if !stream {
            guard trimmed.hasPrefix("{") else {
                guard !isArrayPayload(trimmed) else { throw StoryModelTransportError.malformed }
                guard includeReasoning || hasVisibleAnswer(trimmed) else { throw StoryModelTransportError.empty }
                return Outcome(text: rawBody, toolCalls: [])
            }
            guard let root = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
                throw StoryModelTransportError.malformed
            }
            guard root["tool_calls"] == nil, root["function_call"] == nil,
                  root["arguments"] == nil, root["refusal"] == nil else { throw StoryModelTransportError.malformed }
            let choices = root["choices"] as? [[String: Any]]
            let choice = choices?.first
            let message = choice?["message"] as? [String: Any]
            // Some plugins synthesize a standalone JSON message with no finish_reason.
            let standalone = choices?.count == 1 && choice?["finish_reason"] == nil && choice?["delta"] == nil
                && message?["tool_calls"] == nil && message?["function_call"] == nil && message?["refusal"] == nil
            if root["error"] == nil, root["choices"] == nil || standalone,
               let text = extractTextFromJSON(root, includeReasoning: includeReasoning), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard includeReasoning || hasVisibleAnswer(text) else { throw StoryModelTransportError.empty }
                return Outcome(text: text, toolCalls: [])
            }
        }
        var parser = StoryModelSSEParser(format: stream ? .stream : .json, allowsTools: allowsTools, includeReasoning: includeReasoning)
        for byte in (stream ? rawBody : trimmed).utf8 { _ = try parser.feed(byte) }
        if stream, !parser.hasTerminalStop {
            // Some proxies close after a single line ending on the final data: [DONE].
            // Supply only the missing SSE separator, never synthesize a terminal event.
            _ = try parser.feed(10)
            _ = try parser.feed(10)
        }
        let reply = try parser.finishReply()
        let calls = reply.calls.map {
            ParsedCall(id: $0.id, name: $0.name, arguments: $0.arguments, legacy: $0.legacy, thoughtSignature: $0.thoughtSignature)
        }
        guard includeReasoning || !calls.isEmpty || hasVisibleAnswer(reply.text) else {
            throw StoryModelTransportError.empty
        }
        return Outcome(text: reply.text, toolCalls: calls)
    }

    public static func hasVisibleAnswer(_ text: String) -> Bool {
        let visible = text.contains("<") ? StoryThinkingExtractor.extract(from: text, allowUnclosed: true).prose : text
        return !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Only explicit provider metadata separates reasoning. Never guess from language or prose syntax.
    private static func splitStructuredText(_ parts: [[String: Any]], includeReasoning: Bool) -> String? {
        var thinking = "", prose = ""
        for part in parts {
            let type = part["type"] as? String
            if type == "redacted_thinking" { continue }
            let flag = part["thought"] as? NSNumber
            let isThought = flag.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
            if isThought || type == "thinking" {
                thinking += (part["thinking"] as? String) ?? (part["text"] as? String) ?? ""
            } else if let text = part["text"] as? String {
                prose += text
            }
        }
        guard !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard includeReasoning, !thinking.isEmpty else { return prose }
        // Delimiters inside the reasoning must not close the wrapper or start a Markdown fence.
        let safe = thinking.replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "`", with: "&#96;")
        return "<think>\n\(safe)\n</think>\n" + prose
    }

    private static func extractTextFromJSON(_ root: [String: Any], includeReasoning: Bool) -> String? {
        if let choices = root["choices"] as? [[String: Any]], let first = choices.first {
            if let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if includeReasoning, let reasoning, !reasoning.isEmpty {
                    return "<think>\n\(reasoning)\n</think>\n\(content)"
                }
                return content
            }
            if let text = first["text"] as? String { return text }
        }
        if let content = root["content"] as? [[String: Any]] {
            return splitStructuredText(content, includeReasoning: includeReasoning)
        }
        if let candidates = root["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]] {
            return splitStructuredText(parts, includeReasoning: includeReasoning)
        }
        if let content = root["content"] as? String { return content }
        if let reply = root["reply"] as? String { return reply }
        return nil
    }
}

/// Streams are identified by the native request, never by a plugin-supplied
/// message index. The SSE parser only appends complete UTF-8 scalars. Counting
/// Characters here would drop a combining mark added to the last grapheme.
public struct StoryVirtualOutputStream: Sendable {
    public private(set) var sequence = 0
    public private(set) var received = 0
    private var byteCount = 0
    public init() {}

    public mutating func append(_ parser: StoryModelSSEParser) -> String? {
        let bytes = parser.text.utf8
        guard bytes.count > byteCount else { return nil }
        let delta = String(decoding: bytes.dropFirst(byteCount), as: UTF8.self)
        byteCount = bytes.count
        sequence += 1
        return delta
    }

    /// A processor can withhold or coalesce several packets. Its visible
    /// previews are cumulative, so a late acknowledgement must not rewind UI.
    public mutating func acceptsPreview(_ number: Int) -> Bool {
        guard number > received, number <= sequence else { return false }
        received = number
        return true
    }
}

public struct StoryVirtualGenerationResult: Sendable {
    public let text: String
    /// The verified assistant content before display-only output processing.
    /// Only used to reconstruct a signed Gemini tool turn.
    let nativeContinuationText: String?
    public let rawCalls: [StoryVirtualResponseParser.ParsedCall]
    public let disablesNativeToolLoop: Bool
    public let conflictNotice: String?
    public let reconciledBody: Data?

    public init(
        text: String,
        rawCalls: [StoryVirtualResponseParser.ParsedCall] = [],
        disablesNativeToolLoop: Bool = false,
        conflictNotice: String? = nil,
        reconciledBody: Data? = nil,
        nativeContinuationText: String? = nil
    ) {
        self.reconciledBody = reconciledBody
        self.nativeContinuationText = nativeContinuationText
        self.text = text
        self.rawCalls = rawCalls
        self.disablesNativeToolLoop = disablesNativeToolLoop
        self.conflictNotice = conflictNotice
    }
}

/// One prepared preview can use one WebKit document. A native tool continuation
/// may reuse that grant, but no other draft, generation type or page may do so.
public struct StoryVirtualGenerationEligibility: Sendable {
    public private(set) var requestID: UUID?
    private var generation: StoryGenerationType?
    private var page: String?
    private var inFlight = false
    private var replacedProvisionalView = false

    public init() {}

    public mutating func begin(_ id: UUID) {
        self = Self()
        requestID = id
    }

    public func preparing(_ id: UUID) -> Bool { requestID == id && page == nil }

    /// This covers a view that could not start navigation, never a timeout
    /// or a failed JavaScript event. A used handoff cannot be recreated.
    public mutating func recoverProvisionalNavigation(_ id: UUID, neverCommitted: Bool,
                                                     unchanged: Bool, delivery: StoryRequestDiagnostic.Delivery) -> Bool {
        guard preparing(id), !replacedProvisionalView, neverCommitted, unchanged, delivery == .notSent else {
            return false
        }
        replacedProvisionalView = true
        return true
    }

    public mutating func bind(_ id: UUID, generation: StoryGenerationType, page: String) {
        guard preparing(id), !page.isEmpty else { return }
        self.generation = generation
        self.page = page
    }

    public func rejection(_ id: UUID, generation: StoryGenerationType, page: String) -> StoryRequestDiagnostic.Code? {
        guard requestID == id, self.generation == generation else { return .ticketExpired }
        guard self.page == page else { return .pageChanged }
        return inFlight ? .busy : nil
    }

    public mutating func claim(_ id: UUID, generation: StoryGenerationType, page: String) -> Bool {
        guard rejection(id, generation: generation, page: page) == nil else { return false }
        inFlight = true
        return true
    }

    public mutating func finishRound(_ id: UUID, awaitingTool: Bool) {
        guard requestID == id, inFlight else { return }
        if awaitingTool { inFlight = false } else { self = Self() }
    }

    public mutating func invalidate(_ id: UUID? = nil) {
        if id == nil || requestID == id { self = Self() }
    }

    public mutating func discardDocument() {
        if page != nil { self = Self() }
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
        _ requestID: UUID,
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
        registerTurnExecutor { _, sessionID, configuration, body, _, names, approval, partial in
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
        requestID: UUID = UUID(),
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
        return try await executor(requestID, sessionID, configuration, body, generationType, nativeToolNames, requireDirectApproval, onPartial)
    }
}
