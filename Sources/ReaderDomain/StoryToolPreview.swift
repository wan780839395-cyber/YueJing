import Foundation

public struct StoryToolPreview: Identifiable, Equatable, Sendable {
    public let id: String
    public let summary: String
    public let schema: String
    public let canSimulate: Bool
    public let sampleArguments: String
}

public struct StoryToolTrial: Equatable, Sendable {
    public let result: String
    public let changes: [String]
}

public extension StoryGenerationDraft {
    /// Only show wire declarations. A custom request body may suppress tools otherwise
    /// registered with the draft. Never call a handler imported from a file for a preview.
    var advertisedTools: [StoryToolPreview] {
        guard let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let declarations = request["tools"] as? [[String: Any]] else { return [] }
        let functions: [[String: Any]] = declarations.flatMap { declaration -> [[String: Any]] in
            if configuration.runtime.protocolSettings.kind == .gemini {
                return declaration["functionDeclarations"] as? [[String: Any]] ?? []
            }
            if let item = declaration["function"] as? [String: Any] { return [item] }
            return []
        }
        return functions.compactMap { function in
            guard let name = function["name"] as? String else { return nil }
            let schema = (function["parametersJsonSchema"] ?? function["parameters"]) as? [String: Any] ?? [:]
            let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys, .prettyPrinted])
            let executable = toolDefinitions.contains { $0.name == name && $0.supportsLocalPreview }
            let sample: String
            switch name {
            case "set_branch_variable": sample = #"{"key":"天气","value":"晴"}"#
            case "upsert_worldbook_entry": sample = #"{"keywords":["旧渡口"],"content":"最后一班船已离岸。"}"#
            default: sample = "{}"
            }
            return StoryToolPreview(id: name, summary: function["description"] as? String ?? "",
                                    schema: data.map { String(decoding: $0, as: UTF8.self) } ?? "",
                                    canSimulate: executable, sampleArguments: sample)
        }
    }

    /// Identical built-in handler, a fresh value copy, no commit phase and no model transport.
    func simulateTool(_ name: String, arguments: String) async throws -> StoryToolTrial {
        guard advertisedTools.contains(where: { $0.id == name && $0.canSimulate }) else {
            throw StoryToolExecutionError.missingHandler
        }
        let execution = StoryToolExecution(initialToolState)
        guard let tool = boundTools(for: execution).first(where: { $0.name == name }) else {
            throw StoryToolExecutionError.missingHandler
        }
        let result = try await tool.handle(Data(arguments.utf8))
        let state = await execution.state
        var changes: [String] = []
        for key in state.variableUpdates.keys.sorted() {
            let before = initialToolState.variables[key] ?? "未设置"
            let after = state.variableUpdates[key] ?? ""
            changes.append("\(key)  \(before) → \(after)")
        }
        for (id, entry) in state.entryUpdates.sorted(by: { $0.key < $1.key }) {
            let before = initialToolState.originals[id]?.content ?? "新增世界书"
            changes.append("\(before) → \(entry.content)")
        }
        return StoryToolTrial(result: result, changes: changes)
    }
}
