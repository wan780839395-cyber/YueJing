import Foundation

/// Gemini continuations need the original part order, including signature-only parts.
/// Keep this state request-local. Never put signatures in displayed text or branch records.
struct StoryGeminiPart: Sendable {
    let text: String?
    let thought: Bool?
    let signature: String?
    let call: StoryToolCall?

    func wireValue() throws -> [String: Any] {
        var result: [String: Any] = [:]
        if let text { result["text"] = text }
        if let thought { result["thought"] = thought }
        if let signature { result["thoughtSignature"] = signature }
        if let call {
            var value: [String: Any] = ["name": call.name, "args": try JSONSerialization.jsonObject(with: Data(call.arguments.utf8))]
            if !call.id.isEmpty { value["id"] = call.id }
            result["functionCall"] = value
        }
        return result
    }
}

enum StoryGeminiTools {
    typealias Object = [String: Any]

    static func install(from fields: Object, into target: inout Object) throws {
        guard fields["tools"] != nil || fields["tool_choice"] != nil else { return }
        guard let tools = fields["tools"] as? [Object], !tools.isEmpty else { throw StoryModelWireError.unsupportedTools }
        var names = Set<String>()
        let declarations = try tools.map { item -> Object in
            guard item["type"] as? String == "function", let function = item["function"] as? Object,
                  let name = function["name"] as? String, !name.isEmpty, names.insert(name).inserted,
                  function["description"] == nil || function["description"] is String else {
                throw StoryModelWireError.unsupportedTools
            }
            var declaration: Object = ["name": name]
            declaration["description"] = function["description"] as? String
            if let parameters = function["parameters"] {
                guard let schema = parameters as? Object, schema["type"] as? String == "object" else {
                    throw StoryModelWireError.unsupportedTools
                }
                declaration["parametersJsonSchema"] = schema
            }
            return declaration
        }
        let choice = fields["tool_choice"] ?? "auto"
        let policy: Object
        if let mode = choice as? String {
            switch mode {
            case "auto": policy = ["mode": "AUTO"]
            case "none": policy = ["mode": "NONE"]
            case "required": policy = ["mode": "ANY"]
            default: throw StoryModelWireError.unsupportedTools
            }
        } else {
            guard let selected = choice as? Object, selected["type"] as? String == "function",
                  let function = selected["function"] as? Object, let name = function["name"] as? String,
                  names.contains(name) else { throw StoryModelWireError.unsupportedTools }
            policy = ["mode": "ANY", "allowedFunctionNames": [name]]
        }
        target["tools"] = [["functionDeclarations": declarations]]
        target["toolConfig"] = ["functionCallingConfig": policy]
    }

    /// The native protocol sends complete call arguments unless argument deltas were
    /// explicitly requested. Never interpret a partial call as an empty-argument call.
    static func calls(in data: Data) throws -> [Int: StoryToolCall] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let candidate = (root["candidates"] as? [Object])?.first,
              let content = candidate["content"] as? Object, let parts = content["parts"] as? [Object] else {
            throw StoryModelTransportError.malformed
        }
        var result: [Int: StoryToolCall] = [:]
        for (index, part) in parts.enumerated() where part["functionCall"] != nil {
            guard let call = part["functionCall"] as? Object,
                  let name = call["name"] as? String, !name.isEmpty,
                  call["id"] == nil || (call["id"] as? String)?.isEmpty == false,
                  call["partialArgs"] == nil, call["willContinue"] == nil,
                  call["args"] == nil || call["args"] is Object else { throw StoryModelTransportError.malformed }
            let arguments = try JSONSerialization.data(withJSONObject: call["args"] ?? Object(), options: .sortedKeys)
            result[index] = StoryToolCall(id: call["id"] as? String ?? "", name: name,
                                          arguments: String(decoding: arguments, as: UTF8.self))
        }
        return result
    }

    private static func policy(_ body: Object) throws -> Object {
        guard let config = body["toolConfig"] as? Object, let policy = config["functionCallingConfig"] as? Object else {
            throw StoryModelWireError.unsupportedTools
        }
        return policy
    }

    static func requiresCall(_ body: Data) throws -> Bool {
        guard let payload = try JSONSerialization.jsonObject(with: body) as? Object else {
            throw StoryModelTransportError.malformed
        }
        return try policy(payload)["mode"] as? String == "ANY"
    }

    static func continuation(body: Data, parts: [StoryGeminiPart], tools: [StoryBoundTool],
                             authorize: () throws -> Void) async throws -> Data {
        guard var payload = try JSONSerialization.jsonObject(with: body) as? Object,
              var contents = payload["contents"] as? [Object],
              let groups = payload["tools"] as? [Object], groups.count == 1,
              let declarations = groups.first?["functionDeclarations"] as? [Object] else {
            throw StoryModelWireError.unsupportedTools
        }
        let selection = try policy(payload)
        guard let mode = selection["mode"] as? String, mode == "AUTO" || mode == "ANY",
              selection["allowedFunctionNames"] == nil || selection["allowedFunctionNames"] is [String] else {
            throw StoryModelTransportError.unsupportedTools
        }
        let advertised = Set(declarations.compactMap { $0["name"] as? String })
        let allowed = Set(selection["allowedFunctionNames"] as? [String] ?? Array(advertised))
        let calls = parts.compactMap(\.call)
        guard !calls.isEmpty, advertised.count == declarations.count else { throw StoryModelTransportError.malformed }
        // Validate the entire batch before invoking even its first handler. Handler
        // implementations are supplied by this request, never by the model.
        let work = try calls.map { call -> (StoryBoundTool, Data) in
            guard allowed.contains(call.name), advertised.contains(call.name) else {
                throw StoryModelTransportError.unsupportedTools
            }
            let handler = try StoryBoundTool.resolve(call.name, in: tools)
            let data = Data(call.arguments.utf8)
            guard let args = try? JSONSerialization.jsonObject(with: data) as? Object else { throw StoryModelTransportError.malformed }
            let declaration = declarations.first { $0["name"] as? String == call.name }
            guard StoryToolArgumentSchema.accepts(args, schema: declaration?["parametersJsonSchema"] ?? declaration?["parameters"]) else {
                throw StoryModelTransportError.unsupportedTools
            }
            return (handler, data)
        }
        StoryRequestTrace.current?.tools(.native)
        contents.append(["role": "model", "parts": try parts.map { try $0.wireValue() }])
        var outputs: [Object] = []
        for (call, (tool, data)) in zip(calls, work) {
            try Task.checkCancellation()
            try authorize()
            let text = try await tool.handle(data)
            try Task.checkCancellation()
            guard text.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
            let value = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
            var response: Object = ["name": call.name, "response": (value as? Object) ?? ["result": value]]
            if !call.id.isEmpty { response["id"] = call.id }
            outputs.append(["functionResponse": response])
        }
        contents.append(["role": "user", "parts": outputs])
        payload["contents"] = contents
        payload["toolConfig"] = ["functionCallingConfig": ["mode": "AUTO"]]
        let next = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        guard next.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return next
    }
}
