import Foundation
import JavaScriptCore

/// Isolated, credential-free JavaScriptCore runtime for SillyTavern / JS-Slash-Runner (TavernHelper) scripts.
/// - Exposes ONLY branch-scoped variables, read-only chat/worldbook snapshots, event subscriptions, and prompt injections.
/// - Never exposes file system, Keychain, API keys, network (`fetch`/`XMLHttpRequest`), or arbitrary native bridges.
public struct StoryTavernScriptResult: Equatable, Sendable {
    public let variableUpdates: [String: String]
    public let removedVariables: Set<String>
    public let injectedPrompts: [String]
    public let logs: [String]
    public let errorMessage: String?

    public init(
        variableUpdates: [String: String] = [:],
        removedVariables: Set<String> = [],
        injectedPrompts: [String] = [],
        logs: [String] = [],
        errorMessage: String? = nil
    ) {
        self.variableUpdates = variableUpdates
        self.removedVariables = removedVariables
        self.injectedPrompts = injectedPrompts
        self.logs = logs
        self.errorMessage = errorMessage
    }
}

public enum StoryTavernScriptRuntime {
    /// Executes a script in a fresh isolated `JSContext` with a strict execution deadline.
    /// - Parameters:
    ///   - scriptSource: Raw JavaScript source (from `type: "script"` JSON or `.js` file).
    ///   - eventName: Lifecycle event to emit after script registration (e.g. `"generation_started"`, `"message_received"`, or a button event).
    ///   - eventPayload: Optional string payload (such as latest narration text).
    ///   - variables: Current branch variables snapshot.
    ///   - chatMessages: Read-only array of `(role, content)` pairs from the current branch.
    ///   - worldBookEntries: Read-only array of `(name, content, keywords)` from the current branch.
    ///   - timeoutSeconds: Hard wall-clock deadline to prevent infinite loops from hanging the app.
    public static func run(
        scriptSource: String,
        eventName: String = "generation_started",
        eventPayload: String? = nil,
        variables: [String: String] = [:],
        chatMessages: [(role: String, content: String)] = [],
        worldBookEntries: [(name: String, content: String, keywords: [String])] = [],
        timeoutSeconds: TimeInterval = 1.5
    ) -> StoryTavernScriptResult {
        let trimmed = scriptSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return StoryTavernScriptResult() }

        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            return StoryTavernScriptResult(errorMessage: "无法初始化 JavaScriptCore 隔离虚拟机。")
        }

        var runtimeError: String?
        context.exceptionHandler = { _, exception in
            runtimeError = exception?.toString() ?? "未知脚本异常"
        }

        // Cooperative + deadline guard: abort long-running loops cleanly.
        let deadline = Date().addingTimeInterval(max(0.1, min(5.0, timeoutSeconds)))
        let isTimedOut: @Sendable () -> Bool = { Date() > deadline }

        // Mutable branch-local state collected during this single isolated run.
        var currentVars = variables
        var removedKeys = Set<String>()
        var injectedMap: [String: String] = [:]
        var orderedInjectKeys: [String] = []
        var logs: [String] = []

        // 1. Safe empty browser shims (no real DOM, no network, no storage).
        let bootstrapJS = """
        var window = {};
        var self = window;
        var globalThis = window;
        var document = {
            querySelector: function() { return null; },
            querySelectorAll: function() { return []; },
            getElementById: function() { return null; },
            createElement: function() { return { style: {}, setAttribute: function(){}, appendChild: function(){} }; },
            addEventListener: function() {},
            removeEventListener: function() {}
        };
        window.document = document;
        window.addEventListener = function() {};
        window.removeEventListener = function() {};
        window.localStorage = { getItem: function() { return null; }, setItem: function() {}, removeItem: function() {} };
        var localStorage = window.localStorage;
        var fetch = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var XMLHttpRequest = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var WebSocket = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var __yj_listeners = {};
        function eventOn(name, fn) {
            if (typeof name !== 'string' || typeof fn !== 'function') return;
            if (!__yj_listeners[name]) __yj_listeners[name] = [];
            __yj_listeners[name].push(fn);
        }
        function eventOnce(name, fn) {
            if (typeof name !== 'string' || typeof fn !== 'function') return;
            var wrapped = function() {
                __yj_listeners[name] = (__yj_listeners[name] || []).filter(function(f) { return f !== wrapped; });
                return fn.apply(null, arguments);
            };
            eventOn(name, wrapped);
        }
        function __yj_emit(name, payload) {
            var list = __yj_listeners[name] || [];
            for (var i = 0; i < list.length; i++) {
                if (__yj_isTimedOut()) throw new Error('Script execution timed out');
                list[i](payload);
            }
        }
        function getButtonEvent(name) { return 'button:' + String(name || ''); }
        function appendInexistentScriptButtons() {}
        var console = {
            log: function() { __yj_log(Array.prototype.slice.call(arguments).map(String).join(' ')); },
            warn: function() { __yj_log(Array.prototype.slice.call(arguments).map(String).join(' ')); },
            error: function() { __yj_log(Array.prototype.slice.call(arguments).map(String).join(' ')); }
        };
        """

        let timeoutBlock: @convention(block) () -> Bool = { isTimedOut() }
        context.setObject(timeoutBlock, forKeyedSubscript: "__yj_isTimedOut" as NSString)

        let logBlock: @convention(block) (String) -> Void = { msg in
            if logs.count < 50 { logs.append(msg) }
        }
        context.setObject(logBlock, forKeyedSubscript: "__yj_log" as NSString)

        // 2. Variable bridges
        let getVarBlock: @convention(block) (String) -> String? = { key in
            currentVars[key]
        }
        let setVarBlock: @convention(block) (String, JSValue) -> Void = { key, val in
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { return }
            if val.isNull || val.isUndefined {
                currentVars.removeValue(forKey: k)
                removedKeys.insert(k)
            } else {
                currentVars[k] = val.toString()
                removedKeys.remove(k)
            }
        }
        let getVariablesBlock: @convention(block) () -> [String: String] = {
            currentVars
        }
        let insertOrAssignVarsBlock: @convention(block) ([String: Any]) -> Void = { dict in
            for (k, v) in dict {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                currentVars[key] = String(describing: v)
                removedKeys.remove(key)
            }
        }
        let replaceVarsBlock: @convention(block) ([String: Any]) -> Void = { dict in
            let oldKeys = Set(currentVars.keys)
            var next: [String: String] = [:]
            for (k, v) in dict {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty { next[key] = String(describing: v) }
            }
            removedKeys.formUnion(oldKeys.subtracting(next.keys))
            currentVars = next
        }

        // 3. Prompt injection bridges
        let injectPromptBlock: @convention(block) (String, String) -> Void = { id, content in
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }
            if cleanContent.isEmpty {
                injectedMap.removeValue(forKey: cleanID)
                orderedInjectKeys.removeAll { $0 == cleanID }
            } else {
                if injectedMap[cleanID] == nil { orderedInjectKeys.append(cleanID) }
                injectedMap[cleanID] = cleanContent
            }
        }
        let uninjectPromptBlock: @convention(block) (String) -> Void = { id in
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            injectedMap.removeValue(forKey: cleanID)
            orderedInjectKeys.removeAll { $0 == cleanID }
        }

        // 4. Read-only chat & worldbook snapshots
        let getChatMessagesBlock: @convention(block) () -> [[String: String]] = {
            chatMessages.enumerated().map { idx, msg in
                ["message_id": String(idx), "role": msg.role, "message": msg.content]
            }
        }
        let getWorldbookBlock: @convention(block) () -> [[String: Any]] = {
            worldBookEntries.map { entry in
                ["name": entry.name, "content": entry.content, "keys": entry.keywords]
            }
        }

        context.setObject(getVarBlock, forKeyedSubscript: "getVar" as NSString)
        context.setObject(setVarBlock, forKeyedSubscript: "setVar" as NSString)
        context.setObject(getVariablesBlock, forKeyedSubscript: "getVariables" as NSString)
        context.setObject(insertOrAssignVarsBlock, forKeyedSubscript: "insertOrAssignVariables" as NSString)
        context.setObject(replaceVarsBlock, forKeyedSubscript: "replaceVariables" as NSString)
        context.setObject(injectPromptBlock, forKeyedSubscript: "__yj_injectPrompt" as NSString)
        context.setObject(uninjectPromptBlock, forKeyedSubscript: "__yj_uninjectPrompt" as NSString)
        context.setObject(getChatMessagesBlock, forKeyedSubscript: "getChatMessages" as NSString)
        context.setObject(getWorldbookBlock, forKeyedSubscript: "getWorldbook" as NSString)

        let helperJS = """
        function injectPrompts(items) {
            if (!Array.isArray(items)) return;
            for (var i = 0; i < items.length; i++) {
                var item = items[i];
                if (item && item.id && item.content !== undefined) {
                    __yj_injectPrompt(String(item.id), String(item.content));
                }
            }
        }
        function uninjectPrompts(ids) {
            if (!Array.isArray(ids)) return;
            for (var i = 0; i < ids.length; i++) {
                __yj_uninjectPrompt(String(ids[i]));
            }
        }
        function setExtensionPrompt(key, value) {
            __yj_injectPrompt(String(key || 'ext'), String(value || ''));
        }
        var TavernHelper = {
            getVariables: getVariables,
            getVar: getVar,
            setVar: setVar,
            insertOrAssignVariables: insertOrAssignVariables,
            replaceVariables: replaceVariables,
            injectPrompts: injectPrompts,
            uninjectPrompts: uninjectPrompts,
            getChatMessages: getChatMessages,
            getWorldbook: getWorldbook,
            getLorebook: getWorldbook,
            eventOn: eventOn,
            eventOnce: eventOnce,
            getButtonEvent: getButtonEvent,
            appendInexistentScriptButtons: appendInexistentScriptButtons
        };
        var SillyTavern = {
            getContext: function() {
                return {
                    chat: getChatMessages(),
                    variables: getVariables(),
                    setExtensionPrompt: setExtensionPrompt
                };
            }
        };
        window.TavernHelper = TavernHelper;
        window.SillyTavern = SillyTavern;
        """

        context.evaluateScript(bootstrapJS)
        context.evaluateScript(helperJS)
        if runtimeError == nil && !isTimedOut() {
            context.evaluateScript(trimmed)
        }
        if runtimeError == nil && !isTimedOut() && !eventName.isEmpty {
            let emitFn = context.objectForKeyedSubscript("__yj_emit")
            if let payload = eventPayload {
                emitFn?.call(withArguments: [eventName, payload])
            } else {
                emitFn?.call(withArguments: [eventName])
            }
        }

        if isTimedOut() && runtimeError == nil {
            runtimeError = "脚本执行超时（已安全中止，未写入状态）。"
        }

        if let runtimeError {
            return StoryTavernScriptResult(
                variableUpdates: [:],
                removedVariables: [],
                injectedPrompts: [],
                logs: logs,
                errorMessage: runtimeError
            )
        }

        let updates = currentVars.filter { variables[$0.key] != $0.value }
        let prompts = orderedInjectKeys.compactMap { injectedMap[$0] }
        return StoryTavernScriptResult(
            variableUpdates: updates,
            removedVariables: removedKeys,
            injectedPrompts: prompts,
            logs: logs,
            errorMessage: nil
        )
    }
}
