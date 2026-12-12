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
    /// On the App route the persistent web host owns JavaScript lifecycle events.
    /// Retain separately declared tools and extraction rules without re-evaluating
    /// the same script in a second engine. A pure script has no native work.
    public var nativeDeclarations: Self? {
        guard !tools.isEmpty || !rules.isEmpty else { return nil }
        return .init(id: id, name: name, enabled: enabled, tools: tools, rules: rules)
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
    private let pluginID: String
    private let pluginName: String
    private let captures: [(pattern: NSRegularExpression, group: Int, key: String)]
    private let scriptSource: String?
    init(_ spec: Spec) throws {
        guard !spec.id.isEmpty, !spec.name.isEmpty else { throw StoryGenerationError.unsupported }
        self.pluginID = spec.id
        self.pluginName = spec.name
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
        let ownerID = spec.id
        let ownerName = spec.name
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
                StoryPluginExecutionLogCenter.recordDetached(.init(
                    sessionID: state.sessionID,
                    pluginID: ownerID,
                    pluginName: ownerName,
                    phase: .toolCall,
                    engine: .nativeDeclarative,
                    status: .effective,
                    toolCallsCount: 1,
                    detailSummary: "已调用工具 \(tool.name)"
                ))
                return try JSONEncoder().encode(result.mapValues(render))
            }
        }
        guard bindings.isEmpty else { throw StoryGenerationError.unsupported }
    }

    static func shouldSkipJSCoreForBrowserFetch(_ scriptSource: String) -> Bool {
        scriptSource.utf8.count > 512 * 1024 && StoryTavernPluginMapper.requiresBrowserNetworkHook(scriptSource)
    }

    static func shouldRecordJSCoreFetchSkipLog(scriptSource: String, defaults: UserDefaults = .standard) -> Bool {
        shouldSkipJSCoreForBrowserFetch(scriptSource) && !StoryPluginBridgeSettings.isVirtualFetchBridgeActive(defaults: defaults)
    }

    func beforePromptBuild(_ context: inout StoryPluginContext) {
        guard let scriptSource else { return }
        if Self.shouldSkipJSCoreForBrowserFetch(scriptSource) {
            if Self.shouldRecordJSCoreFetchSkipLog(scriptSource: scriptSource) {
                StoryPluginExecutionLogCenter.recordDetached(.init(
                    sessionID: context.sessionID,
                    pluginID: pluginID,
                    pluginName: pluginName,
                    phase: .preGeneration,
                    engine: .jsCore,
                    status: .partialNetworkOnly,
                    detailSummary: "虚拟 fetch 网络桥当前已暂停或被绕过，原生沙箱已跳过脚本 fetch 拦截。"
                ))
            }
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let storedLS = StoryPluginWebStorageStore.shared.loadLocalStorage()
        let mergedVars = context.macroVariables.merging(context.pendingVariables) { _, new in new }
        let globalSnapshot = StoryGlobalVariablesStore.load()
        let result = StoryTavernScriptRuntime.run(
            scriptSource: scriptSource,
            sessionID: context.sessionID,
            eventName: "generation_started",
            variables: mergedVars,
            localStorage: storedLS,
            globalVariables: globalSnapshot,
            onSetGlobalVariable: { key, value in
                StoryGlobalVariablesStore.set(value, forKey: key)
            },
            chatMessages: context.chatMessages.map { (role: $0.role, content: $0.content) },
            worldBookEntries: context.worldBookEntries.map { (name: $0.name, content: $0.content, keywords: $0.keywords) }
        )
        let durationMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        let saved = persistLocalStorageChanges(from: result, initial: storedLS)
        if let err = result.errorMessage ?? (saved ? nil : "脚本存储冲突或保存失败，原数据已保留。") {
            StoryPluginExecutionLogCenter.recordDetached(.init(
                sessionID: context.sessionID,
                pluginID: pluginID,
                pluginName: pluginName,
                phase: .preGeneration,
                engine: .jsCore,
                status: err.contains("超时") ? .timedOut : .failed,
                durationMs: durationMs,
                detailSummary: err
            ))
            return
        }
        for (k, v) in result.variableUpdates { context.pendingVariables[k] = v }
        for key in result.removedVariables { context.pendingVariables.removeValue(forKey: key) }
        let varChanges = result.variableUpdates.count + result.removedVariables.count
        let injectCount = result.injectedPrompts.count
        StoryPluginExecutionLogCenter.recordDetached(.init(
            sessionID: context.sessionID,
            pluginID: pluginID,
            pluginName: pluginName,
            phase: .preGeneration,
            engine: .jsCore,
            status: (varChanges > 0 || injectCount > 0) ? .effective : .noOp,
            durationMs: durationMs,
            promptInjectionsCount: injectCount,
            variableUpdatesCount: varChanges,
            detailSummary: result.logs.first ?? ""
        ))
    }

    func afterModelReply(_ narration: String, context: inout StoryPluginContext) {
        let text = narration as NSString
        var regexUpdates = 0
        for capture in captures {
            guard let match = capture.pattern.firstMatch(in: narration, range: NSRange(location: 0, length: text.length)) else { continue }
            let range = match.range(at: capture.group)
            if range.location != NSNotFound {
                context.pendingVariables[capture.key] = text.substring(with: range)
                regexUpdates += 1
            }
        }
        if regexUpdates > 0 {
            StoryPluginExecutionLogCenter.recordDetached(.init(
                sessionID: context.sessionID,
                pluginID: pluginID,
                pluginName: pluginName,
                phase: .postReply,
                engine: .nativeDeclarative,
                status: .effective,
                variableUpdatesCount: regexUpdates,
                detailSummary: "回复正则捕获 \(regexUpdates) 项变量"
            ))
        }
        guard let scriptSource else { return }
        if scriptSource.utf8.count > 512 * 1024 && StoryTavernPluginMapper.requiresBrowserNetworkHook(scriptSource) {
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let storedLS = StoryPluginWebStorageStore.shared.loadLocalStorage()
        let mergedVars = context.macroVariables.merging(context.pendingVariables) { _, new in new }
        let globalSnapshot = StoryGlobalVariablesStore.load()
        let result = StoryTavernScriptRuntime.run(
            scriptSource: scriptSource,
            sessionID: context.sessionID,
            eventName: "message_received",
            eventPayload: narration,
            variables: mergedVars,
            localStorage: storedLS,
            globalVariables: globalSnapshot,
            onSetGlobalVariable: { key, value in
                StoryGlobalVariablesStore.set(value, forKey: key)
            },
            chatMessages: context.chatMessages.map { (role: $0.role, content: $0.content) },
            worldBookEntries: context.worldBookEntries.map { (name: $0.name, content: $0.content, keywords: $0.keywords) }
        )
        let durationMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        let saved = persistLocalStorageChanges(from: result, initial: storedLS)
        if let err = result.errorMessage ?? (saved ? nil : "脚本存储冲突或保存失败，原数据已保留。") {
            StoryPluginExecutionLogCenter.recordDetached(.init(
                sessionID: context.sessionID,
                pluginID: pluginID,
                pluginName: pluginName,
                phase: .postReply,
                engine: .jsCore,
                status: err.contains("超时") ? .timedOut : .failed,
                durationMs: durationMs,
                detailSummary: err
            ))
            return
        }
        for (k, v) in result.variableUpdates { context.pendingVariables[k] = v }
        for key in result.removedVariables { context.pendingVariables.removeValue(forKey: key) }
        let varChanges = result.variableUpdates.count + result.removedVariables.count
        let injectCount = result.injectedPrompts.count
        StoryPluginExecutionLogCenter.recordDetached(.init(
            sessionID: context.sessionID,
            pluginID: pluginID,
            pluginName: pluginName,
            phase: .postReply,
            engine: .jsCore,
            status: (varChanges > 0 || injectCount > 0) ? .effective : .noOp,
            durationMs: durationMs,
            promptInjectionsCount: injectCount,
            variableUpdatesCount: varChanges,
            detailSummary: result.logs.first ?? ""
        ))
    }

    private func persistLocalStorageChanges(from result: StoryTavernScriptResult, initial: [String: String]) -> Bool {
        guard result.errorMessage == nil, !result.localStorageUpdates.isEmpty || !result.removedLocalStorageKeys.isEmpty else { return true }
        var next = initial
        for (k, v) in result.localStorageUpdates { next[k] = v }
        for k in result.removedLocalStorageKeys { next.removeValue(forKey: k) }
        return StoryPluginWebStorageStore.shared.replaceLocalStorage(next, matching: initial)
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
