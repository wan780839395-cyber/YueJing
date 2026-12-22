import CoreFoundation
import CryptoKit
import Foundation

/// A single, independently reviewed chat-shaped exchange. The caller
/// owns its tool loop. No native tool, script, branch history or retry is added.
public struct StoryHostAgentRequest: Sendable {
    typealias Object = [String: Any]
    typealias Failure = StoryHostGenerationRequest.Failure

    fileprivate struct Seal: Sendable {
        let prefix: Data
        let signatures: [String: String]
    }

    /// Kept only by the page that initiated the call. No opaque signature or
    /// model reasoning is returned to JavaScript or persisted in chat state.
    public struct Continuation: Sendable {
        fileprivate let configuration: StoryModelConfiguration
        fileprivate var batches: [String: Seal]
        fileprivate let wireHistory: StoryTavernWireHistory

        fileprivate func matches(_ target: StoryModelConfiguration) -> Bool {
            configuration.matchesSelection(target)
        }
    }

    public struct Response: Sendable {
        public let status: Int
        public let json: String
        public let continuation: Continuation
    }

    public let body: Data
    private let history: Continuation
    private let chat: Data
    private let adapter: StoryTavernWireAdapter
    private let policy: StoryTurnToolPolicy
    private let prefix: Data
    private let previousCallIDs: Set<String>

    public func matches(_ current: StoryModelConfiguration?) -> Bool {
        guard let current else { return false }
        return history.matches(current)
    }

    public init(payload: Data, configuration: StoryModelConfiguration, allowCustomEndpoint: Bool,
                previous: Continuation? = nil) throws {
        guard payload.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        guard var root = try JSONSerialization.jsonObject(with: payload) as? Object,
              let model = root["model"] as? String, model.utf8.elementsEqual(configuration.model.utf8),
              let rows = root.removeValue(forKey: "messages") as? [Object], !rows.isEmpty else { throw Failure.parameters }
        let stream = root.removeValue(forKey: "stream") ?? false
        guard Self.isBoolean(stream), let n = StoryHostGenerationRequest.number(root.removeValue(forKey: "n") ?? 1),
              n.compare(NSNumber(value: 1)) == .orderedSame else { throw Failure.parameters }
        let declared = try StoryChatToolWire(root)
        let legacy = declared.legacy
        let declarationKey = legacy ? "functions" : "tools"
        let selectionKey = legacy ? "function_call" : "tool_choice"
        let tools = (root.removeValue(forKey: declarationKey) as? [Object]) ?? []
        let choice = root.removeValue(forKey: selectionKey) ?? "auto"
        if let url = try StoryHostGenerationRequest.assertedEndpoint(root) {
            guard allowCustomEndpoint else { throw Failure.disabled }
            guard StoryHostGenerationRequest.matches(url, configuration: configuration) else { throw Failure.target }
        }
        for name in ["apiurl", "url", "reverse_proxy", "custom_url", "proxy_password"] { root.removeValue(forKey: name) }
        // These are local routing hints, never provider arguments. Only
        // disabled provider-dependent features are representable here.
        if let source = root.removeValue(forKey: "chat_completion_source") {
            guard source is String else { throw Failure.parameters }
        }
        for key in ["enable_web_search", "request_images"] {
            if let value = root.removeValue(forKey: key), !Self.isFalse(value) { throw Failure.parameters }
        }
        if let post = root.removeValue(forKey: "custom_prompt_post_processing") {
            guard let raw = post as? String, StoryPromptPostProcessing(tavernValue: raw) != nil else {
                throw Failure.parameters
            }
        }
        if let info = root.removeValue(forKey: "router_unicode_input") {
            guard let object = info as? Object, object.count == 1, let raw = object["user_floor"],
                  let value = StoryHostGenerationRequest.number(raw), let floor = Int(exactly: value.doubleValue),
                  floor >= 0 else { throw Failure.parameters }
        }
        var wire = try StoryHostGenerationRequest.checkedParameters(root)
        wire["stream"] = stream
        wire["n"] = 1
        let schema = try StoryChatToolWire([declarationKey: tools, selectionKey: "auto"])
        for item in tools {
            guard legacy || (item.count == 2 && item["type"] as? String == "function"),
                  let fn = legacy ? Optional(item) : (item["function"] as? Object),
                  Set(fn.keys).isSubset(of: ["name", "description", "parameters", "strict"]),
                  let name = fn["name"] as? String, Self.isIdentifier(name),
                  fn["description"] == nil || fn["description"] is String,
                  fn["strict"] == nil || Self.isBoolean(fn["strict"]),
                  let params = fn["parameters"] as? Object, params["type"] as? String == "object",
                  params["properties"] == nil || params["properties"] is Object,
                  params["required"] == nil || params["required"] is [String]
            else { throw StoryModelTransportError.unsupportedTools }
        }
        if !tools.isEmpty || choice as? String != "auto" {
            if !tools.isEmpty { wire[declarationKey] = tools }
            wire[selectionKey] = choice
        }
        let priorHistory = previous.flatMap { $0.matches(configuration) ? $0.wireHistory : nil }
        var history = Continuation(configuration: configuration, batches: [:],
                                   wireHistory: priorHistory ?? StoryTavernWireHistory())
        let prior = previous?.matches(configuration) == true ? previous?.batches ?? [:] : [:]
        // A signature is specific to the tool definitions as well as the
        // exact message prefix, local page and credential.
        var digest = try Self.extend(Data(), with: [declarationKey: tools])
        var awaitingLegacy: String?
        var messages: [Object] = [], seen = Set<String>(), outstanding = Set<String>()
        for var row in rows {
            guard let role = row["role"] as? String, row["content"] is String else { throw Failure.messages }
            digest = try Self.extend(digest, with: row)
            if let expected = awaitingLegacy {
                guard role == "function", row.count == 3, row["name"] as? String == expected else {
                    throw Failure.messages
                }
                awaitingLegacy = nil
            } else if role == "tool" {
                guard row.count == 3, let id = row["tool_call_id"] as? String, outstanding.remove(id) != nil else {
                    throw Failure.messages
                }
            } else {
                guard outstanding.isEmpty, ["system", "assistant", "user"].contains(role) else { throw Failure.messages }
                if let function = row["function_call"] as? Object {
                    guard legacy, role == "assistant", row.count == 3, function.count == 2,
                          let name = function["name"] as? String, let args = function["arguments"] as? String else {
                        throw Failure.messages
                    }
                    try schema.check([.init(id: "legacy_function_call", name: name, arguments: args, legacy: true)],
                                     requireDeclarations: true)
                    awaitingLegacy = name
                } else if let values = row["tool_calls"] {
                    guard role == "assistant", row.count == 3, var calls = values as? [Object],
                          let first = calls.first?["id"] as? String else { throw Failure.messages }
                    let batch = try calls.map { call -> StoryToolCall in
                        guard call.count == 3, let id = call["id"] as? String, Self.isIdentifier(id), seen.insert(id).inserted,
                              call["type"] as? String == "function", let function = call["function"] as? Object,
                              function.count == 2, let name = function["name"] as? String,
                              let args = function["arguments"] as? String else { throw Failure.messages }
                        return StoryToolCall(id: id, name: name, arguments: args)
                    }
                    try schema.check(batch, requireDeclarations: true)
                    outstanding = Set(batch.map(\.id))
                    if let seal = prior[first] {
                        guard seal.prefix == digest else { throw Failure.messages }
                        for index in calls.indices {
                            if let value = seal.signatures[batch[index].id] {
                                calls[index]["extra_content"] = ["google": ["thought_signature": value]]
                            }
                        }
                        history.batches[first] = seal
                        row["tool_calls"] = calls
                    }
                } else if row.count != 2 { throw Failure.messages }
            }
            messages.append(row)
        }
        guard outstanding.isEmpty, awaitingLegacy == nil else { throw Failure.messages }
        wire["messages"] = messages
        chat = try JSONSerialization.data(withJSONObject: wire, options: .sortedKeys)
        let names = Set((declared.declared ?? []).compactMap { $0["name"] as? String })
        policy = try StoryTurnToolPolicy(original: chat, final: chat, native: [], registered: names)
        // A caller-owned tool cannot be dispatched from a partial argument.
        // Keep its requested upstream mode but collect and validate the whole
        // exchange before returning one sanitized message to this page.
        adapter = try StoryTavernWireAdapter(configuration: configuration, chat: chat, history: history.wireHistory,
                                             bufferReply: true)
        guard adapter.body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        body = adapter.body
        self.history = history
        prefix = digest
        previousCallIDs = seen
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    private static func isBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func isFalse(_ value: Any?) -> Bool { isBoolean(value) && value as? Bool == false }

    private static func extend(_ prefix: Data, with json: Any) throws -> Data {
        var hash = SHA256()
        hash.update(data: prefix)
        hash.update(data: try JSONSerialization.data(withJSONObject: json, options: .sortedKeys))
        return Data(hash.finalize())
    }

    /// Hard failures have a status and a sanitized retry hint. Never pass
    /// through an upstream error body, response header set, or provider ID.
    func response(status: Int, mime: String, retryAfter: String?, data: Data) throws -> Response {
        guard (200...599).contains(status) else { throw StoryModelTransportError.unsupportedResponse }
        guard status != 206 else { throw StoryModelTransportError.truncated }
        var envelope: Object = ["status": status]
        var next = history
        if let hint = StoryModelTransport.safeRetryAfter(retryAfter) { envelope["retryAfter"] = hint }
        if !(200..<300).contains(status) {
            envelope["body"] = ["error": ["message": "HTTP \(status)"]]
        } else {
            guard data.count <= StoryModelSSEParser.maxBytes, let raw = String(data: data, encoding: .utf8),
                  !StoryVirtualResponseParser.isEventStream(raw, contentType: mime),
                  let root = try JSONSerialization.jsonObject(with: data) as? Object, root["error"] == nil,
                  let choices = root["choices"] as? [Object], choices.count == 1, let choice = choices.first,
                  let message = choice["message"] as? Object, message["role"] as? String == "assistant",
                  let end = choice["finish_reason"] as? String, ["stop", "tool_calls", "function_call"].contains(end),
                  message["content"] == nil || message["content"] is NSNull || message["content"] is String,
                  let request = try JSONSerialization.jsonObject(with: chat) as? Object
            else { throw StoryModelTransportError.malformed }
            let result = try StoryVirtualResponseParser.validatedResponse(rawBody: raw, contentType: mime,
                                                                             allowsTools: true, includeReasoning: false)
            let calls = result.toolCalls.map(\.wireCall)
            let text = message["content"] as? String ?? ""
            var clean: Object = ["role": "assistant", "content": text]
            // resolve validates the complete batch against the reviewed request
            // before returning any calls to the independent page.
            let decision = try policy.resolve(result, trace: StoryRequestTrace.current)
            guard !decision.textOnly else { throw StoryModelTransportError.unsupportedTools }
            if let first = calls.first, first.legacy {
                guard end == "function_call", calls.count == 1, try StoryChatToolWire(request).legacy else {
                    throw StoryModelTransportError.unsupportedTools
                }
                clean["function_call"] = ["name": first.name, "arguments": first.arguments]
            } else if let first = calls.first {
                guard end == "tool_calls" else { throw StoryModelTransportError.unsupportedTools }
                // The shared parser can join fragments by index for SSE.
                // Independent JSON must have one complete record per call.
                guard let received = message["tool_calls"] as? [Object], received.count == calls.count else {
                    throw StoryModelTransportError.malformed
                }
                for (row, call) in zip(received, calls) {
                    guard Self.isIdentifier(call.id), !previousCallIDs.contains(call.id),
                          row["type"] as? String == "function",
                          let id = row["id"] as? String, id.utf8.elementsEqual(call.id.utf8),
                          let function = row["function"] as? Object,
                          let name = function["name"] as? String, name.utf8.elementsEqual(call.name.utf8),
                          let args = function["arguments"] as? String, args.utf8.elementsEqual(call.arguments.utf8)
                    else { throw StoryModelTransportError.malformed }
                }
                var signatures: [String: String] = [:]
                clean["tool_calls"] = calls.map { call -> Object in
                    signatures[call.id] = call.thoughtSignature
                    return ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
                }
                if !signatures.isEmpty || history.configuration.runtime.protocolSettings.kind == .gemini {
                    next.batches[first.id] = Seal(prefix: try Self.extend(prefix, with: clean), signatures: signatures)
                }
            } else {
                guard end == "stop", !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw StoryModelTransportError.empty
                }
            }
            let output: Object = ["message": clean, "finish_reason": end]
            envelope["body"] = ["choices": [output]]
        }
        let json = try JSONSerialization.data(withJSONObject: envelope, options: .sortedKeys)
        return Response(status: status, json: String(decoding: json, as: UTF8.self), continuation: next)
    }

    public func sendAfterReview() async throws -> Response {
        try Task.checkCancellation()
        let buffer = Buffer()
        do {
            try await StoryModelTransport.streamTavernExchange(
                adapter,
                onHTTPHeaders: { status, type, retry in await buffer.headers(status, type, retry) },
                onChunk: { part in await buffer.append(part) }
            )
        } catch StoryModelTransportError.http {
            // Non-chat exchanges throw after the header callback. Use that
            // same response to return just the status and safe retry hint.
        }
        try Task.checkCancellation()
        return try await buffer.finish(self)
    }

    private actor Buffer {
        private var data = Data(), status = 0, mime = ""
        private var retryAfter: String?

        func headers(_ status: Int, _ mime: String, _ retry: String?) {
            self.status = status
            self.mime = mime
            retryAfter = retry
        }

        func append(_ part: Data) {
            if (200..<300).contains(status) { data.append(part) }
        }

        func finish(_ request: StoryHostAgentRequest) throws -> Response {
            try request.response(status: status, mime: mime, retryAfter: retryAfter, data: data)
        }
    }
}
