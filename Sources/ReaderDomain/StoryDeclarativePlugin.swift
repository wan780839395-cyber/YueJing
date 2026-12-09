import Foundation

/// A lifecycle plugin may also publish request-local tools.
public protocol StoryPlugin: StoryNativePlugin {
    var tools: [StoryModelTool] { get }
}

/// JSON uses single-key tagged rules/actions, e.g. {"setVariable":{"key":"sky","value":"{{arg.sky}}"}}.
/// Tool arguments map required string field names to descriptions. Template values support
/// {{arg.name}}, {{var.key}} and (after an upsert in this call) {{entry.id}}. Keys are literal.
/// Substitutions are not recursive. Missing references fail the call rather than inventing data.
public struct StoryDeclarativePluginSpec: Codable, Sendable, Identifiable {
    public let id: String, name: String, enabled: Bool
    public let tools: [Tool], rules: [Rule]
    public var scriptSource: String?

    public init(id: String, name: String, enabled: Bool, tools: [Tool], rules: [Rule], scriptSource: String? = nil) {
        self.id = id; self.name = name; self.enabled = enabled
        self.tools = tools; self.rules = rules; self.scriptSource = scriptSource
    }
    public struct Tool: Codable, Sendable {
        public let name: String, description: String, arguments: [String: String]
    }

    public enum Rule: Codable, Sendable {
        case onToolCall(toolName: String, actions: [Action], result: [String: String])
        /// First match; group 0 is the whole match. Unmatched optional groups do not write.
        case afterModelReply(pattern: String, group: Int, key: String)
    }

    public enum Action: Codable, Sendable {
        case setVariable(key: String, value: String)
        case upsertWorldBook(id: String?, content: String, keywords: [String]?)
    }
}

struct StoryDeclarativePlugin: StoryPlugin {
    typealias Spec = StoryDeclarativePluginSpec
    let tools: [StoryModelTool]
    private let captures: [(pattern: NSRegularExpression, group: Int, key: String)]
    private let scriptSource: String?
    init(_ spec: Spec) throws {
        guard !spec.id.isEmpty, !spec.name.isEmpty else { throw StoryGenerationError.unsupported }
        var captures: [(NSRegularExpression, Int, String)] = []
        var bindings: [String: ([Spec.Action], [String: String])] = [:]
        for rule in spec.rules {
            switch rule {
            case let .onToolCall(name, actions, result):
                guard bindings[name] == nil else { throw StoryGenerationError.unsupported }
                bindings[name] = (actions, result)
            case let .afterModelReply(pattern, group, key):
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let regex = try? NSRegularExpression(pattern: pattern), (0...regex.numberOfCaptureGroups).contains(group)
                else { throw StoryGenerationError.unsupported }
                captures.append((regex, group, key))
            }
        }
        self.captures = captures
        self.scriptSource = spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? spec.scriptSource : nil
        // by a trusted request-local handler; otherwise fail only that call, never invent a receipt.
        let names = spec.tools.map(\.name)
        guard Set(names).count == names.count else { throw StoryGenerationError.unsupported }
        tools = try spec.tools.map { tool in
            let binding = bindings.removeValue(forKey: tool.name)
            if binding == nil, let native = StoryPluginHost.xbTool(tool.name) { return native }
            let schema: [String: Any] = ["type": "object", "properties": tool.arguments.mapValues { ["type": "string", "description": $0] },
                                         "required": tool.arguments.keys.sorted(), "additionalProperties": false]
            return StoryModelTool(name: tool.name, description: tool.description, parameters: try JSONSerialization.data(withJSONObject: schema)) { data, state in
                guard let (actions, result) = binding else { throw StoryToolExecutionError.missingHandler }
                guard let arguments = try? JSONDecoder().decode([String: String].self, from: data),
                      Set(arguments.keys) == Set(tool.arguments.keys) else { throw StoryModelTransportError.malformed }
                var template = CallTemplate(arguments: arguments)
                func render(_ source: String) throws -> String {
                    try template.render(source, variables: state.variables)
                }
                for action in actions {
                    switch action {
                    case let .setVariable(key, template):
                        let value = try render(template)
                        try state.setVariable(key: key, value: value)
                    case let .upsertWorldBook(id, content, keywords):
                        let target = try id.map(render), text = try render(content), keys = try keywords?.map(render)
                        template.entryID = try state.upsertWorldBookEntry(id: target, content: text, keywords: keys).id
                    }
                }
                return try JSONEncoder().encode(result.mapValues(render))
            }
        }
        guard bindings.isEmpty else { throw StoryGenerationError.unsupported }
    }

    func beforePromptBuild(_ context: inout StoryPluginContext) {
        guard let scriptSource else { return }
        let result = StoryTavernScriptRuntime.run(
            scriptSource: scriptSource,
            sessionID: context.sessionID,
            eventName: "generation_started",
            variables: context.pendingVariables,
            chatMessages: context.chatMessages.map { (role: $0.role, content: $0.content) },
            worldBookEntries: context.worldBookEntries.map { (name: $0.name, content: $0.content, keywords: $0.keywords) }
        )
        guard result.errorMessage == nil else { return }
        for (k, v) in result.variableUpdates { context.pendingVariables[k] = v }
        for key in result.removedVariables { context.pendingVariables.removeValue(forKey: key) }
    }

    func afterModelReply(_ narration: String, context: inout StoryPluginContext) {
        let text = narration as NSString
        for capture in captures {
            guard let match = capture.pattern.firstMatch(in: narration, range: NSRange(location: 0, length: text.length)) else { continue }
            let range = match.range(at: capture.group)
            if range.location != NSNotFound { context.pendingVariables[capture.key] = text.substring(with: range) }
        }
        guard let scriptSource else { return }
        let result = StoryTavernScriptRuntime.run(
            scriptSource: scriptSource,
            sessionID: context.sessionID,
            eventName: "message_received",
            eventPayload: narration,
            variables: context.pendingVariables,
            chatMessages: context.chatMessages.map { (role: $0.role, content: $0.content) },
            worldBookEntries: context.worldBookEntries.map { (name: $0.name, content: $0.content, keywords: $0.keywords) }
        )
        guard result.errorMessage == nil else { return }
        for (k, v) in result.variableUpdates { context.pendingVariables[k] = v }
        for key in result.removedVariables { context.pendingVariables.removeValue(forKey: key) }
    }
}

/// Single-pass substitution: model-controlled values are appended literally and are never parsed.
private struct CallTemplate {
    let arguments: [String: String]
    var entryID: String?
    var remaining = StoryBuffer.maxBytes // Shared by all actions and result fields in one call.

    mutating func render(_ source: String, variables: [String: String]) throws -> String {
        var rest = source[...], output = ""
        func append<S: StringProtocol>(_ text: S) throws {
            remaining -= text.utf8.count
            guard remaining >= 0 else { throw StoryGenerationError.budget }
            output.append(contentsOf: text)
        }
        while let open = rest.range(of: "{{") {
            try append(rest[..<open.lowerBound])
            rest = rest[open.upperBound...]
            guard let close = rest.range(of: "}}") else { throw StoryModelTransportError.malformed }
            let token = rest[..<close.lowerBound]
            let value: String?
            if token.hasPrefix("arg.") { value = arguments[String(token.dropFirst(4))] }
            else if token.hasPrefix("var.") { value = variables[String(token.dropFirst(4))] }
            else if token == "entry.id" { value = entryID }
            else { value = nil }
            guard let value else { throw StoryModelTransportError.malformed }
            try append(value)
            rest = rest[close.upperBound...]
        }
        try append(rest)
        return output
    }
}
