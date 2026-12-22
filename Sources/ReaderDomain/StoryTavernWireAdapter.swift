import CoreFoundation
import CryptoKit
import Foundation

/// Native-only context for a single tool conversation. A Gemini thought
/// signature is valid only with the original part order, account and prefix.
/// Never send it to the page, store it in a draft or reconstruct it from JS.
public final class StoryTavernWireHistory: @unchecked Sendable {
    @TaskLocal public static var current: StoryTavernWireHistory?

    fileprivate struct Batch: Sendable {
        let configuration: StoryModelConfiguration
        let prefix: Data
        let parts: [StoryGeminiPart]
        let ids: [String]
    }
    private let lock = NSLock()
    private var batches: [Data: Batch] = [:]

    public init() {}

    fileprivate func remember(_ batch: Batch) {
        lock.withLock { batches[batch.prefix] = batch }
    }

    fileprivate func match(_ digest: Data, for configuration: StoryModelConfiguration) throws -> Batch {
        guard let batch = lock.withLock({ batches[digest] }), configuration.matchesSelection(batch.configuration) else {
            throw StoryModelWireError.unsupportedBridge
        }
        return batch
    }
}

/// The host edits a chat draft. Only this adapter translates its final
/// wire representation. The vault, endpoint and consent stay native.
public struct StoryTavernWireAdapter: Sendable {
    typealias Object = [String: Any]
    let configuration: StoryModelConfiguration
    public let body: Data
    let stream: Bool
    let supportsCalls: Bool
    let legacy: Bool
    private let history: StoryTavernWireHistory?
    private let prefix: Data

    private static func extend(_ prefix: Data, _ row: Object) throws -> Data {
        var hash = SHA256()
        hash.update(data: prefix)
        hash.update(data: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys))
        return Data(hash.finalize())
    }

    /// Reject an altered fetch response before any native handler can write.
    /// Recheck the actual next request in init after its own fetch hooks run.
    static func verifyToolPrefix(_ rows: [Object], for selection: StoryModelConfiguration) throws {
        guard let history = StoryTavernWireHistory.current else { throw StoryModelWireError.unsupportedBridge }
        let digest = try rows.reduce(Data(), extend)
        _ = try history.match(digest, for: selection)
    }

    private static func bool(_ value: Any?) throws -> Bool {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
            throw StoryModelWireError.unsupportedBridge
        }
        return value.boolValue
    }

    public init(configuration: StoryModelConfiguration, chat: Data, history: StoryTavernWireHistory? = nil,
                bufferReply: Bool = false) throws {
        guard chat.count <= StoryBuffer.maxBytes,
              var fields = try JSONSerialization.jsonObject(with: chat) as? Object else { throw StoryModelWireError.messages }
        self.configuration = configuration
        self.history = history
        let kind = configuration.runtime.protocolSettings.kind
        let tools = try StoryChatToolWire(fields)
        legacy = tools.legacy
        supportsCalls = tools.declared?.isEmpty == false && tools.choice as? String != "none"
        let requested = try fields["stream"].map { try Self.bool($0) } ?? configuration.runtime.streamEnabled
        stream = requested && !bufferReply
        if kind == .chat {
            prefix = Data()
            body = try StoryModelWire.encode(configuration: configuration, body: chat)
            return
        }

        guard (fields["model"] as? String)?.utf8.elementsEqual(configuration.model.utf8) == true,
              let rows = fields["messages"] as? [Object], !rows.isEmpty else { throw StoryModelWireError.messages }
        if let n = fields.removeValue(forKey: "n") {
            guard StoryHostGenerationRequest.number(n)?.doubleValue == 1 else { throw StoryModelWireError.unsupportedBridge }
        }
        if let options = fields.removeValue(forKey: "stream_options") {
            guard let value = options as? Object, Set(value.keys).isSubset(of: ["include_usage"]) else {
                throw StoryModelWireError.unsupportedBridge
            }
            if let usage = value["include_usage"], try Self.bool(usage) { throw StoryModelWireError.unsupportedBridge }
        }
        if fields["max_tokens"] != nil && fields["max_completion_tokens"] != nil {
            throw StoryModelWireError.unsupportedBridge
        }
        if let output = fields["response_format"] {
            guard let output = output as? Object, let type = output["type"] as? String,
                  (type == "json_schema" || output.count == 1),
                  (output["json_schema"] as? Object)?["strict"] as? Bool != true else {
                throw StoryModelWireError.outputFormat
            }
        }
        if tools.choice as? String == "none" ||
            ((tools.declared?.isEmpty ?? true) && (tools.choice == nil || tools.choice as? String == "auto")) {
            for key in ["tools", "tool_choice", "functions", "function_call"] { fields.removeValue(forKey: key) }
        } else if kind == .text, fields["tools"] != nil || fields["functions"] != nil || fields["tool_choice"] != nil || fields["function_call"] != nil {
            throw StoryModelWireError.unsupportedBridge
        } else if kind == .gemini, tools.legacy {
            guard let functions = tools.declared else { throw StoryModelWireError.unsupportedTools }
            fields["tools"] = functions.map { ["type": "function", "function": $0] as Object }
            let choice = fields.removeValue(forKey: "function_call")
            fields.removeValue(forKey: "functions")
            if let function = choice as? Object { fields["tool_choice"] = ["type": "function", "function": function] as Object }
            else { fields["tool_choice"] = choice }
        }

        var supported: Set<String> = ["model", "messages", "stream", "temperature", "top_p", "stop", "seed",
                                      "max_tokens", "max_completion_tokens", "presence_penalty", "frequency_penalty", "response_format"]
        if kind == .gemini {
            supported.formUnion(["tools", "tool_choice", "top_k"])
            for declaration in (fields["tools"] as? [Object]) ?? [] {
                guard Set(declaration.keys).isSubset(of: ["function", "type"]),
                      let fn = declaration["function"] as? Object,
                      Set(fn.keys).isSubset(of: ["name", "description", "parameters", "strict"]),
                      fn["strict"] == nil || (fn["strict"] as? Bool == false) else {
                    throw StoryModelWireError.unsupportedTools
                }
            }
        } else {
            supported.formUnion(["logit_bias", "reasoning_effort"])
            supported.formUnion(fields.keys.filter(StoryPresetSampling.supports))
        }
        guard Set(fields.keys).isSubset(of: supported) else { throw StoryModelWireError.unsupportedBridge }

        var digest = Data(), index = 0
        var plain: [Object] = []
        while index < rows.count {
            let row = rows[index]
            if row["tool_calls"] != nil || row["function_call"] != nil { break }
            guard Set(row.keys) == ["role", "content"], let role = row["role"] as? String,
                  ["system", "user", "assistant"].contains(role), row["content"] is String else {
                throw StoryModelWireError.messages
            }
            plain.append(row)
            digest = try Self.extend(digest, row)
            index += 1
        }
        fields["messages"] = plain
        let encoded = try StoryModelWire.encode(configuration: configuration,
            body: JSONSerialization.data(withJSONObject: fields, options: .sortedKeys))
        guard index < rows.count else {
            prefix = digest
            body = encoded
            return
        }
        guard kind == .gemini, let history, var request = try JSONSerialization.jsonObject(with: encoded) as? Object,
              var contents = request["contents"] as? [Object] else { throw StoryModelWireError.unsupportedBridge }
        while index < rows.count {
            let row = rows[index]
            guard row["role"] as? String == "assistant" else { throw StoryModelWireError.messages }
            digest = try Self.extend(digest, row)
            let seal = try history.match(digest, for: configuration)
            let calls = seal.parts.compactMap(\.call)
            guard !calls.isEmpty, calls.count == seal.ids.count else { throw StoryModelWireError.unsupportedTools }
            contents.append(["role": "model", "parts": try seal.parts.map { try $0.wireValue() }])
            index += 1
            var answers: [Object] = []
            for (call, id) in zip(calls, seal.ids) {
                guard rows.indices.contains(index), let text = rows[index]["content"] as? String else {
                    throw StoryModelWireError.messages
                }
                let answer = rows[index]
                guard answer.count == 3,
                      (answer["role"] as? String == "tool" && answer["tool_call_id"] as? String == id) ||
                      (tools.legacy && answer["role"] as? String == "function" && answer["name"] as? String == call.name) else {
                    throw StoryModelWireError.unsupportedTools
                }
                let value = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
                var response: Object = ["name": call.name, "response": (value as? Object) ?? ["result": value]]
                if !call.id.isEmpty { response["id"] = call.id }
                answers.append(["functionResponse": response])
                digest = try Self.extend(digest, answer)
                index += 1
            }
            contents.append(["role": "user", "parts": answers])
        }
        request["contents"] = contents
        prefix = digest
        body = try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
    }

    private func packet(_ message: Object, finish: String?) throws -> Data {
        var choice: Object = ["index": 0, stream ? "delta" : "message": message]
        if let finish { choice["finish_reason"] = finish } else { choice["finish_reason"] = NSNull() }
        let json = try JSONSerialization.data(withJSONObject: ["choices": [choice]], options: .sortedKeys)
        guard stream else { return json }
        var packet = Data("data: ".utf8)
        packet.append(json)
        packet.append(Data("\n\n".utf8))
        return packet
    }

    func delta(_ visible: String, first: Bool) throws -> Data {
        var message: Object = ["content": visible]
        if first { message["role"] = "assistant" }
        return try packet(message, finish: nil)
    }

    func finish(_ reply: StoryModelReply, emitted: Int = 0) throws -> Data {
        var message: Object = ["role": "assistant", "content": reply.text]
        var end = "stop"
        if !reply.calls.isEmpty {
            guard supportsCalls, !legacy || reply.calls.count == 1,
                  let parts = reply.geminiParts, parts.compactMap(\.call).count == reply.calls.count else {
                throw StoryModelTransportError.unsupportedTools
            }
            var ids: [String] = []
            let calls = try reply.calls.map { call -> Object in
                let id = call.id.isEmpty ? "call_" + UUID().uuidString : call.id
                guard !ids.contains(id), (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is Object else {
                    throw StoryModelTransportError.malformed
                }
                ids.append(id)
                return ["id": id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
            }
            end = legacy ? "function_call" : "tool_calls"
            if legacy { message[end] = calls.first?["function"] } else { message[end] = calls }
            let digest = try Self.extend(prefix, message)
            history?.remember(.init(configuration: configuration, prefix: digest, parts: parts, ids: ids))
            if stream && !legacy {
                message[end] = calls.enumerated().map { index, call -> Object in
                    var delta = call
                    delta["index"] = index
                    return delta
                }
            }
        }
        if stream {
            guard emitted <= reply.text.utf8.count else { throw StoryModelTransportError.malformed }
            if emitted > 0 { message.removeValue(forKey: "role") }
            message["content"] = String(decoding: reply.text.utf8.dropFirst(emitted), as: UTF8.self)
        }
        var result = try packet(message, finish: end)
        if stream { result.append(Data("data: [DONE]\n\n".utf8)) }
        return result
    }
}

/// Partial updates are cumulative. Emit each UTF-8 scalar once, including
/// when a combining mark extends the previous grapheme.
actor StoryTavernReplyWriter {
    private var emitted = 0
    private var failure: Error?
    let adapter: StoryTavernWireAdapter
    let send: @Sendable (Data) async -> Void

    init(_ adapter: StoryTavernWireAdapter, send: @escaping @Sendable (Data) async -> Void) {
        self.adapter = adapter
        self.send = send
    }

    func partial(_ text: String) async {
        guard adapter.stream, failure == nil, text.utf8.count > emitted else { return }
        do {
            let packet = try adapter.delta(String(decoding: text.utf8.dropFirst(emitted), as: UTF8.self), first: emitted == 0)
            emitted = text.utf8.count
            await send(packet)
        } catch { failure = error }
    }

    func finish(_ reply: StoryModelReply) async throws {
        if let failure { throw failure }
        try await send(adapter.finish(reply, emitted: emitted))
    }
}

/// Change framing only when a chat gateway answered in the other mode.
/// Normal SSE stays incremental and retains the provider's payload. A JSON
/// answer to stream:true becomes a single complete event, never a replay.
actor StoryTavernChatFraming {
    typealias Object = [String: Any]
    private let stream: Bool
    private let headers: @Sendable (Int, String, String?) async -> Void
    private let chunk: @Sendable (Data) async -> Void
    private var response: (status: Int, mime: String, retry: String?)?
    private var holding = Data()
    private var mode: Mode = .detect
    private enum Mode { case detect, pass, toEvents, toMessage, done }

    init(stream: Bool, headers: @escaping @Sendable (Int, String, String?) async -> Void,
         chunk: @escaping @Sendable (Data) async -> Void) {
        self.stream = stream
        self.headers = headers
        self.chunk = chunk
    }

    func begin(_ status: Int, _ mime: String, _ retry: String?) async {
        guard response == nil else { return }
        response = (status, mime, retry)
        if status == 206 { return }
        if !(200..<300).contains(status) {
            mode = .pass
            await headers(status, mime, retry)
        }
    }

    func append(_ bytes: Data) async {
        guard let response, mode != .done, response.status != 206 else { return }
        if mode == .pass { await chunk(bytes); return }
        holding.append(bytes)
        guard mode == .detect else { return }
        // The first significant ASCII byte is enough. Do not try to
        // decode partial UTF-8 characters or wait for a whole SSE line.
        guard let first = bytes.first(where: { StoryModelSSEParser.openingByte($0) != .prefix }) else { return }
        let opening = StoryModelSSEParser.openingByte(first)
        let events = opening == .event, json = opening == .json
        if json, stream { mode = .toEvents; return }
        if events, !stream { mode = .toMessage; return }
        mode = .pass
        let initial = holding
        holding = Data()
        let mime = events ? "text/event-stream" : (json ? "application/json" : response.mime)
        await headers(response.status, mime, response.retry)
        await chunk(initial)
    }

    func finish() async throws {
        guard let response, mode != .done else { return }
        let source = mode
        mode = .done
        guard response.status != 206 else { throw StoryModelTransportError.truncated }
        if source == .pass { return }
        guard source != .detect else { throw StoryModelTransportError.empty }
        let converted: Data
        let mime: String
        switch source {
        case .toEvents:
            guard var root = try JSONSerialization.jsonObject(with: holding) as? Object,
                  root["error"] == nil, let choices = root["choices"] as? [Object], !choices.isEmpty else {
                throw StoryModelTransportError.malformed
            }
            root["choices"] = try choices.map { entry -> Object in
                var choice = entry
                guard var delta = choice.removeValue(forKey: "message") as? Object,
                      choice["delta"] == nil, choice["finish_reason"] is String else {
                    throw StoryModelTransportError.malformed
                }
                if let calls = delta["tool_calls"] as? [Object] {
                    delta["tool_calls"] = calls.enumerated().map { index, call -> Object in
                        var result = call
                        if result["index"] == nil { result["index"] = index }
                        return result
                    }
                }
                choice["delta"] = delta
                return choice
            }
            if root["object"] as? String == "chat.completion" { root["object"] = "chat.completion.chunk" }
            var event = Data("data: ".utf8)
            event.append(try JSONSerialization.data(withJSONObject: root, options: .sortedKeys))
            event.append(Data("\n\ndata: [DONE]\n\n".utf8))
            converted = event
            mime = "text/event-stream"
        case .toMessage:
            guard let raw = String(data: holding, encoding: .utf8) else { throw StoryModelTransportError.malformed }
            let reply = try StoryVirtualResponseParser.validatedResponse(rawBody: raw, contentType: "text/event-stream",
                                                                          allowsTools: true, includeReasoning: false)
            var message: Object = ["role": "assistant", "content": reply.text]
            var reason = "stop"
            if let first = reply.toolCalls.first {
                reason = first.legacy ? "function_call" : "tool_calls"
                let calls = reply.toolCalls.map { call -> Object in
                    var value: Object = ["id":call.id, "type":"function",
                                         "function":["name":call.name, "arguments":call.arguments]]
                    if let signature = call.thoughtSignature {
                        value["extra_content"] = ["google":["thought_signature":signature]]
                    }
                    return value
                }
                if first.legacy { message[reason] = calls.first?["function"] } else { message[reason] = calls }
            }
            let choice: Object = ["index": 0, "message":message, "finish_reason":reason]
            converted = try JSONSerialization.data(withJSONObject: ["choices":[choice]], options: .sortedKeys)
            mime = "application/json"
        case .detect, .pass, .done: return
        }
        holding = Data()
        guard converted.count <= StoryModelSSEParser.maxBytes else { throw StoryModelTransportError.responseTooLarge }
        await headers(response.status, mime, response.retry)
        await chunk(converted)
    }
}
