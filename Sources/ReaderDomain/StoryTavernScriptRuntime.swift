import Foundation
import JavaScriptCore

public enum StoryTavernHostEvent: String, CaseIterable, Sendable {
    case messageSent = "MESSAGE_SENT"
    case messageReceived = "MESSAGE_RECEIVED"
    case generationStarted = "GENERATION_STARTED"
    case generationEnded = "GENERATION_ENDED"
    case chatChanged = "CHAT_CHANGED"
}

/// Isolated, credential-free JavaScriptCore runtime for SillyTavern / JS-Slash-Runner (TavernHelper) scripts.
/// - Host capabilities are opt-in; scripts never receive a transport or credentials.
/// - Never exposes file system, Keychain, API keys, network (`fetch`/`XMLHttpRequest`), or arbitrary native bridges.
public struct StoryTavernScriptResult: Equatable, Sendable {
    public let variableUpdates: [String: String]
    public let removedVariables: Set<String>
    public let localStorageUpdates: [String: String]
    public let removedLocalStorageKeys: Set<String>
    public let injectedPrompts: [String]
    public let logs: [String]
    public let errorMessage: String?

    public init(
        variableUpdates: [String: String] = [:],
        removedVariables: Set<String> = [],
        localStorageUpdates: [String: String] = [:],
        removedLocalStorageKeys: Set<String> = [],
        injectedPrompts: [String] = [],
        logs: [String] = [],
        errorMessage: String? = nil
    ) {
        self.variableUpdates = variableUpdates
        self.removedVariables = removedVariables
        self.localStorageUpdates = localStorageUpdates
        self.removedLocalStorageKeys = removedLocalStorageKeys
        self.injectedPrompts = injectedPrompts
        self.logs = logs
        self.errorMessage = errorMessage
    }
}

public enum StoryTavernScriptRuntime {
    public struct HostContext: Sendable {
        public var sessionID: UUID?
        /// Explicit host capability: nil means no cross-session variable access.
        public var globalVariables: [String: String]?
        public var onSetGlobalVariable: (@Sendable (String, String?) -> Void)?
        public var generateRaw: (@Sendable (_ prompt: String, _ systemPrompt: String?) async throws -> String)?
        public var onUpsertWorldbookEntry: (@Sendable (_ title: String, _ content: String, _ keywords: [String]) -> Void)?
        public var onSetPresetEntryEnabled: (@Sendable (_ identifier: String, _ enabled: Bool) -> Void)?

        public init(sessionID: UUID? = nil, generateRaw: (@Sendable (String, String?) async throws -> String)? = nil,
                    onUpsertWorldbookEntry: (@Sendable (String, String, [String]) -> Void)? = nil,
                    onSetPresetEntryEnabled: (@Sendable (String, Bool) -> Void)? = nil) {
            self.sessionID = sessionID
            self.generateRaw = generateRaw
            self.onUpsertWorldbookEntry = onUpsertWorldbookEntry
            self.onSetPresetEntryEnabled = onSetPresetEntryEnabled
        }
    }

    // Owned by one run. Only plain strings cross the await into host code.
    private final class Execution {
        struct Request {
            let prompt: String, systemPrompt: String?
            let resolve: JSValue, reject: JSValue
        }
        var requests: [Request] = []
        var deadline: Date
        var error: String?
        init(timeout: TimeInterval) { deadline = Date().addingTimeInterval(max(0.1, min(5, timeout))) }
        var timedOut: Bool { Date() > deadline }
    }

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
        sessionID: UUID? = nil,
        eventName: String = "generation_started",
        eventPayload: String? = nil,
        variables: [String: String] = [:],
        localStorage: [String: String] = [:],
        globalVariables: [String: String]? = nil,
        onSetGlobalVariable: (@Sendable (String, String?) -> Void)? = nil,
        chatMessages: [(role: String, content: String)] = [],
        worldBookEntries: [(name: String, content: String, keywords: [String])] = [],
        timeoutSeconds: TimeInterval = 1.5
    ) -> StoryTavernScriptResult {
        let execution = Execution(timeout: timeoutSeconds)
        var resolvedHost = HostContext(sessionID: sessionID)
        resolvedHost.globalVariables = globalVariables
        resolvedHost.onSetGlobalVariable = onSetGlobalVariable
        return start(scriptSource, eventName, eventPayload, variables, localStorage, chatMessages, worldBookEntries, resolvedHost, execution)()
    }

    /// Resolve JS generation promises on this run, without blocking a JS thread or sharing its context with the host.
    public static func run(scriptSource: String, eventName: String = "generation_started", eventPayload: String? = nil,
                           variables: [String: String] = [:], localStorage: [String: String] = [:],
                           chatMessages: [(role: String, content: String)] = [],
                           worldBookEntries: [(name: String, content: String, keywords: [String])] = [],
                           hostContext: HostContext, timeoutSeconds: TimeInterval = 1.5) async -> StoryTavernScriptResult {
        let execution = Execution(timeout: timeoutSeconds)
        let finish = start(scriptSource, eventName, eventPayload, variables, localStorage, chatMessages, worldBookEntries, hostContext, execution)
        defer { execution.requests.removeAll() }
        while let generate = hostContext.generateRaw, !execution.requests.isEmpty, execution.error == nil,
              !execution.timedOut, !Task.isCancelled {
            let request = execution.requests.removeFirst()
            let waiting = Date()
            do {
                let text = try await generate(request.prompt, request.systemPrompt)
                execution.deadline.addTimeInterval(Date().timeIntervalSince(waiting))
                if !Task.isCancelled { request.resolve.call(withArguments: [text]) }
            } catch {
                execution.deadline.addTimeInterval(Date().timeIntervalSince(waiting))
                if !Task.isCancelled { request.reject.call(withArguments: ["Host generation failed"]) }
            }
        }
        if Task.isCancelled { execution.error = "Script cancelled" }
        return finish()
    }

    private static func start(_ scriptSource: String, _ eventName: String, _ eventPayload: String?,
                              _ variables: [String: String], _ localStorage: [String: String],
                              _ chatMessages: [(role: String, content: String)],
                              _ worldBookEntries: [(name: String, content: String, keywords: [String])],
                              _ host: HostContext, _ execution: Execution) -> () -> StoryTavernScriptResult {
        let trimmed = scriptSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return { StoryTavernScriptResult() } }

        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            return { StoryTavernScriptResult(errorMessage: "无法初始化 JavaScriptCore 隔离虚拟机。") }
        }

        context.exceptionHandler = { _, exception in
            execution.error = exception?.toString() ?? "未知脚本异常"
        }
        var mutations: [() -> Void] = []

        // Mutable branch-local state collected during this single isolated run.
        var currentVars = variables
        var currentLS = localStorage
        var removedLSKeys = Set<String>()
        var globals = host.globalVariables ?? [:]
        var removedKeys = Set<String>()
        var injectedMap: [String: StoryHostPromptInjection] = [:]
        var removedPromptIDs = Set<String>()
        var orderedInjectKeys: [String] = []
        var logs: [String] = []

        // 1. Safe browser & storage shims (persisted localStorage snapshot, no network).
        let bootstrapJS = """
        var window = {};
        var self = window;
        var globalThis = window;
        var performance = { now: function() { return Date.now(); } };
        window.performance = performance;
        if (typeof atob !== 'function') {
            var __b64c = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
            var atob = function(str) {
                var s = String(str || '').replace(/=+$/, '');
                var out = '';
                for (var bc = 0, bs = 0, buf, idx = 0; (buf = s.charAt(idx++)); ~buf && (bs = bc % 4 ? bs * 64 + buf : buf, bc++ % 4) ? (out += String.fromCharCode(255 & (bs >> ((-2 * bc) & 6)))) : 0) {
                    buf = __b64c.indexOf(buf);
                }
                return out;
            };
            var btoa = function(str) {
                var s = String(str || ''), out = '';
                for (var block = 0, charCode, i = 0, map = __b64c; s.charAt(i | 0) || ((map = '='), i % 1); out += map.charAt(63 & (block >> (8 - (i % 1) * 8)))) {
                    charCode = s.charCodeAt(i += 3 / 4);
                    if (charCode > 0xFF) throw new Error('btoa failed');
                    block = (block << 8) | charCode;
                }
                return out;
            };
        }
        if (typeof TextEncoder !== 'function') {
            var TextEncoder = function() {};
            TextEncoder.prototype.encode = function(str) {
                var utf8 = unescape(encodeURIComponent(String(str || '')));
                var arr = new Uint8Array(utf8.length);
                for (var i = 0; i < utf8.length; i++) arr[i] = utf8.charCodeAt(i);
                return arr;
            };
        }
        if (typeof TextDecoder !== 'function') {
            var TextDecoder = function() {};
            TextDecoder.prototype.decode = function(bytes) {
                if (!bytes) return '';
                var s = '';
                for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
                try { return decodeURIComponent(escape(s)); } catch (_) { return s; }
            };
        }
        window.atob = atob; window.btoa = btoa;
        window.TextEncoder = TextEncoder; window.TextDecoder = TextDecoder;
        var document = {
            head: { appendChild: function(){}, querySelector: function() { return null; } },
            body: { appendChild: function(){}, querySelector: function() { return null; } },
            documentElement: { clientWidth: 390, clientHeight: 844 },
            querySelector: function() { return null; },
            querySelectorAll: function() { return []; },
            getElementById: function() { return null; },
            createElement: function() { return { style: {}, classList: { add: function(){}, remove: function(){}, toggle: function(){} }, setAttribute: function(){}, appendChild: function(){}, addEventListener: function(){} }; },
            addEventListener: function() {},
            removeEventListener: function() {}
        };
        window.document = document;
        window.addEventListener = function() {};
        window.removeEventListener = function() {};
        window.localStorage = {
            getItem: function(k) { return __yj_lsGet(String(k)); },
            setItem: function(k, v) { __yj_lsSet(String(k), String(v == null ? '' : v)); },
            removeItem: function(k) { __yj_lsRemove(String(k)); },
            clear: function() { __yj_lsClear(); },
            key: function(i) { var ks = __yj_lsKeys(); return ks[i] !== undefined ? ks[i] : null; },
            get length() { return __yj_lsKeys().length; }
        };
        var localStorage = window.localStorage;
        var fetch = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var XMLHttpRequest = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var WebSocket = function() { throw new Error('Network access is disabled in YueJing script sandbox'); };
        var __yj_listeners = Object.create(null);
        var tavern_events = Object.freeze(__yj_eventNames);
        window.tavern_events = tavern_events;
        function __yj_eventKey(name) {
            return Object.prototype.hasOwnProperty.call(tavern_events, name.toUpperCase()) ? name.toUpperCase() : name;
        }
        function eventOn(name, fn) {
            if (typeof name !== 'string' || typeof fn !== 'function') return;
            name = __yj_eventKey(name);
            if (!__yj_listeners[name]) __yj_listeners[name] = [];
            __yj_listeners[name].push(fn);
        }
        function eventMakeFirst(name, fn) {
            if (typeof name !== 'string' || typeof fn !== 'function') return;
            name = __yj_eventKey(name);
            if (!__yj_listeners[name]) __yj_listeners[name] = [];
            __yj_listeners[name].unshift(fn);
        }
        function eventOff(name, fn) {
            if (typeof name !== 'string') return;
            name = __yj_eventKey(name);
            if (!__yj_listeners[name]) return;
            if (typeof fn === 'function') __yj_listeners[name] = __yj_listeners[name].filter(function(f) { return f !== fn; });
            else __yj_listeners[name] = [];
        }
        function eventOnce(name, fn) {
            if (typeof name !== 'string' || typeof fn !== 'function') return;
            name = __yj_eventKey(name);
            var wrapped = function() {
                __yj_listeners[name] = (__yj_listeners[name] || []).filter(function(f) { return f !== wrapped; });
                return fn.apply(null, arguments);
            };
            eventOn(name, wrapped);
        }
        function __yj_emit(name, payload) {
            name = __yj_eventKey(name);
            var list = __yj_listeners[name] || [];
            for (var i = 0; i < list.length; i++) {
                if (__yj_isTimedOut()) throw new Error('Script execution timed out');
                __yj_observe(list[i](payload));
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

        let names = StoryTavernHostEvent.allCases.map(\.rawValue)
        context.setObject(Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }), forKeyedSubscript: "__yj_eventNames" as NSString)
        let timeoutBlock: @convention(block) () -> Bool = { execution.timedOut }
        context.setObject(timeoutBlock, forKeyedSubscript: "__yj_isTimedOut" as NSString)

        let logBlock: @convention(block) (String) -> Void = { msg in
            if logs.count < 50 { logs.append(msg) }
        }
        context.setObject(logBlock, forKeyedSubscript: "__yj_log" as NSString)

        let lsGetBlock: @convention(block) (String) -> String? = { key in currentLS[key] }
        let lsSetBlock: @convention(block) (String, String) -> Void = { key, value in
            currentLS[key] = value
            removedLSKeys.remove(key)
        }
        let lsRemoveBlock: @convention(block) (String) -> Void = { key in
            currentLS.removeValue(forKey: key)
            removedLSKeys.insert(key)
        }
        let lsClearBlock: @convention(block) () -> Void = {
            removedLSKeys.formUnion(currentLS.keys)
            currentLS.removeAll()
        }
        let lsKeysBlock: @convention(block) () -> [String] = { Array(currentLS.keys) }
        context.setObject(lsGetBlock, forKeyedSubscript: "__yj_lsGet" as NSString)
        context.setObject(lsSetBlock, forKeyedSubscript: "__yj_lsSet" as NSString)
        context.setObject(lsRemoveBlock, forKeyedSubscript: "__yj_lsRemove" as NSString)
        context.setObject(lsClearBlock, forKeyedSubscript: "__yj_lsClear" as NSString)
        context.setObject(lsKeysBlock, forKeyedSubscript: "__yj_lsKeys" as NSString)

        // 2. Variable bridges (JSON-aware + dotted StoryVariablePath compatible)
        func jsValueToStored(_ val: JSValue) -> (raw: String, anyObj: Any)? {
            if val.isNull || val.isUndefined { return nil }
            if val.isString {
                let s = val.toString() ?? ""
                return (s, s)
            }
            if val.isBoolean {
                let b = val.toBool()
                return (b ? "true" : "false", b)
            }
            if val.isNumber, let n = val.toNumber() {
                return (n.stringValue, n)
            }
            if let obj = val.toObject(), JSONSerialization.isValidJSONObject(obj),
               let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let jsonStr = String(data: data, encoding: .utf8) {
                return (jsonStr, obj)
            }
            let s = val.toString() ?? ""
            return (s, s)
        }
        func swiftAnyToStored(_ value: Any) -> String {
            if let s = value as? String { return s }
            if let b = value as? Bool { return b ? "true" : "false" }
            if let n = value as? NSNumber { return n.stringValue }
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
               let jsonStr = String(data: data, encoding: .utf8) {
                return jsonStr
            }
            return String(describing: value)
        }
        func hydratedMap(_ vars: [String: String]) -> [String: Any] {
            var out: [String: Any] = [:]
            for (k, raw) in vars {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
                   let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: []) {
                    out[k] = obj
                } else {
                    out[k] = raw
                }
            }
            return out
        }

        let getVarBlock: @convention(block) (String) -> Any? = { key in
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = StoryVariablePath.read(k, in: currentVars) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
               let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: []) {
                return obj
            }
            return raw
        }
        let setVarBlock: @convention(block) (String, JSValue) -> Void = { key, val in
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { return }
            if let converted = jsValueToStored(val) {
                if let root = StoryVariablePath.write(converted.anyObj, at: k, in: &currentVars) {
                    removedKeys.remove(root)
                }
            } else {
                if k.contains("."), let root = StoryVariablePath.write(nil, at: k, in: &currentVars) {
                    _ = root
                } else {
                    currentVars.removeValue(forKey: k)
                    removedKeys.insert(k)
                }
            }
        }
        let getVariablesBlock: @convention(block) () -> [String: Any] = {
            hydratedMap(currentVars)
        }
        let insertOrAssignVarsBlock: @convention(block) ([String: Any]) -> Void = { dict in
            for (k, v) in dict {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                if let root = StoryVariablePath.write(v, at: key, in: &currentVars) {
                    removedKeys.remove(root)
                } else {
                    currentVars[key] = swiftAnyToStored(v)
                    removedKeys.remove(key)
                }
            }
        }
        let replaceVarsBlock: @convention(block) ([String: Any]) -> Void = { dict in
            let oldKeys = Set(currentVars.keys)
            var next: [String: String] = [:]
            for (k, v) in dict {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty { next[key] = swiftAnyToStored(v) }
            }
            removedKeys.formUnion(oldKeys.subtracting(next.keys))
            currentVars = next
        }

        if host.globalVariables != nil {
            let snapshot: @convention(block) () -> [String: Any] = { hydratedMap(globals) }
            context.setObject(snapshot, forKeyedSubscript: "__yj_globals" as NSString)
            if let publish = host.onSetGlobalVariable {
                let update: @convention(block) (String, JSValue) -> Void = { key, value in
                    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !k.isEmpty else { return }
                    let converted = jsValueToStored(value)
                    if k.contains(".") {
                        var mutableGlobals = globals
                        if let root = StoryVariablePath.write(converted?.anyObj, at: k, in: &mutableGlobals) {
                            let newRoot = mutableGlobals[root]
                            globals[root] = newRoot
                            mutations.append { publish(root, newRoot) }
                        }
                    } else {
                        let text = converted?.raw
                        globals[k] = text
                        mutations.append { publish(k, text) }
                    }
                }
                context.setObject(update, forKeyedSubscript: "__yj_setGlobal" as NSString)
            }
        }

        // 3. Prompt injection bridges
        let injectPromptBlock: @convention(block) (String, String, String, String, Int, Int) -> Void = { id, content, role, position, depth, order in
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }
            if cleanContent.isEmpty {
                injectedMap.removeValue(forKey: cleanID)
                removedPromptIDs.insert(cleanID)
                orderedInjectKeys.removeAll { $0 == cleanID }
            } else {
                if injectedMap[cleanID] == nil { orderedInjectKeys.append(cleanID) }
                removedPromptIDs.remove(cleanID)
                injectedMap[cleanID] = .init(id: cleanID, role: role, content: cleanContent, position: position, depth: depth, order: order)
            }
        }
        let uninjectPromptBlock: @convention(block) (String) -> Void = { id in
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            injectedMap.removeValue(forKey: cleanID)
            removedPromptIDs.insert(cleanID)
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

        let enqueue: @convention(block) (String, JSValue, JSValue, JSValue) -> Void = { prompt, system, resolve, reject in
            execution.requests.append(.init(prompt: prompt, systemPrompt: system.isNull || system.isUndefined ? nil : system.toString(),
                                            resolve: resolve, reject: reject))
        }
        if host.generateRaw != nil { context.setObject(enqueue, forKeyedSubscript: "__yj_generate" as NSString) }
        if let upsert = host.onUpsertWorldbookEntry {
            let block: @convention(block) (String, String, JSValue) -> Void = { title, content, value in
                guard value.isArray, let keywords = value.toArray() as? [String] else {
                    execution.error = "Expected an array of worldbook keywords"
                    return
                }
                mutations.append { upsert(title, content, keywords) }
            }
            context.setObject(block, forKeyedSubscript: "__yj_upsert" as NSString)
        }
        if let toggle = host.onSetPresetEntryEnabled {
            let block: @convention(block) (String, Bool) -> Void = { id, enabled in mutations.append { toggle(id, enabled) } }
            context.setObject(block, forKeyedSubscript: "__yj_toggle" as NSString)
        }
        let report: @convention(block) (String) -> Void = { execution.error = $0 }
        context.setObject(report, forKeyedSubscript: "__yj_error" as NSString)

        let helperJS = """
        function injectPrompts(items) {
            if (!Array.isArray(items)) return;
            for (var i = 0; i < items.length; i++) {
                var item = items[i];
                if (item && item.id && item.content !== undefined) {
                    __yj_injectPrompt(String(item.id), String(item.content), String(item.role || 'system'),
                        String(item.position || 'before_prompt'), Number(item.depth) || 0, Number(item.order) || 0);
                }
            }
        }
        function uninjectPrompts(ids) {
            if (!Array.isArray(ids)) return;
            for (var i = 0; i < ids.length; i++) {
                __yj_uninjectPrompt(String(ids[i]));
            }
        }
        function setExtensionPrompt(key, value, position, depth, scan, role) {
            var positions = ['after_prompt', 'in_chat', 'before_prompt'];
            var roles = ['system', 'user', 'assistant'];
            __yj_injectPrompt(String(key || 'ext'), String(value || ''), roles[role] || String(role || 'system'),
                positions[position] || String(position || 'before_prompt'), Number(depth) || 0, 0);
        }
        function __yj_observe(result) {
            if (result && typeof result.then === 'function') Promise.resolve(result).catch(function(e) { __yj_error(String(e)); });
        }
        function generateRaw(prompt, systemPrompt) {
            if (prompt && typeof prompt === 'object') { systemPrompt = prompt.systemPrompt; prompt = prompt.prompt; }
            if (typeof __yj_generate !== 'function') throw new Error('Host generation unavailable');
            if (typeof prompt !== 'string') throw new TypeError('Expected a prompt string');
            return new Promise(function(resolve, reject) { __yj_generate(prompt, systemPrompt, resolve, reject); });
        }
        var generateQuietPrompt = generateRaw;
        var TavernHelper = {
            generateRaw: generateRaw,
            generateQuietPrompt: generateQuietPrompt,
            upsertWorldbookEntry: function(title, content, keywords) {
                if (typeof __yj_upsert !== 'function') throw new Error('Worldbook editing unavailable');
                if (typeof title !== 'string' || typeof content !== 'string') throw new TypeError('Expected title and content strings');
                __yj_upsert(title, content, keywords || []);
            },
            setPresetEntryEnabled: function(identifier, enabled) {
                if (typeof __yj_toggle !== 'function') throw new Error('Preset editing unavailable');
                if (typeof identifier !== 'string' || typeof enabled !== 'boolean') throw new TypeError('Expected identifier and boolean');
                __yj_toggle(identifier, enabled);
            },
            getVariables: function(opts) {
                const type = typeof opts === 'string' ? opts : (opts && opts.type) || 'chat';
                if (type === 'global') return typeof __yj_globals === 'function' ? __yj_globals() : {};
                return type === 'chat' ? getVariables() : {};
            },
            getGlobalVar: function(key) { return this.getVariables('global')[key]; },
            setGlobalVar: function(key, value) {
                if (typeof __yj_setGlobal !== 'function') throw new Error('Global writes unavailable');
                __yj_setGlobal(String(key), value);
            },
            getLastMessageId: function() { return getChatMessages().length - 1; },
            updateVariablesWith: function(updater, opts) {
                const type = typeof opts === 'string' ? opts : (opts && opts.type) || 'chat';
                if (type !== 'chat' && type !== 'global') throw new Error('Unknown variable scope');
                const before = this.getVariables(type), copy = Object.assign(Object.create(null), before);
                const next = updater(copy) || copy;
                if (type === 'chat') replaceVariables(next);
                else {
                    Object.keys(before).forEach(k => { if (!Object.prototype.hasOwnProperty.call(next, k)) this.setGlobalVar(k, null); });
                    Object.keys(next).forEach(k => { if (next[k] !== before[k]) this.setGlobalVar(k, next[k]); });
                }
                return next;
            },
            substituteParams: function(text) {
                return String(text || '').replace(/\\{\\{(user|char|getvar::[^{}]+|getglobalvar::[^{}]+|xbgetvar::[^{}]+|var::[^{}]+)\\}\\}/gi, function(raw, body) {
                    const lower = body.toLowerCase();
                    if (lower === 'user') return 'User';
                    if (lower === 'char') return 'Character';
                    const sep = body.indexOf('::');
                    if (sep < 0) return raw;
                    const kind = lower.slice(0, sep);
                    const key = body.slice(sep + 2);
                    const val = kind === 'getglobalvar' ? window.TavernHelper.getGlobalVar(key) : getVar(key);
                    if (val === undefined || val === null) return '';
                    return typeof val === 'string' ? val : JSON.stringify(val);
                });
            },
            getLorebookEntries: getWorldbook,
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
                    eventTypes: tavern_events,
                    event_types: tavern_events,
                    eventSource: { on: eventOn, once: eventOnce, makeFirst: eventMakeFirst, off: eventOff, removeListener: eventOff },
                    chat: getChatMessages(),
                    variables: getVariables(),
                    extensionSettings: window.extension_settings || {},
                    setExtensionPrompt: setExtensionPrompt
                };
            }
        };
        TavernHelper.substitudeMacros = TavernHelper.substituteParams;
        window.TavernHelper = TavernHelper;
        window.SillyTavern = SillyTavern;
        """

        context.evaluateScript(bootstrapJS)
        context.evaluateScript(helperJS)
        if execution.error == nil && !execution.timedOut, let result = context.evaluateScript(trimmed) {
            context.objectForKeyedSubscript("__yj_observe")?.call(withArguments: [result])
        }
        if execution.error == nil && !execution.timedOut && !eventName.isEmpty {
            let emitFn = context.objectForKeyedSubscript("__yj_emit")
            if let payload = eventPayload {
                emitFn?.call(withArguments: [eventName, payload])
            } else {
                emitFn?.call(withArguments: [eventName])
            }
        }

        return {
            if let error = execution.error { return StoryTavernScriptResult(logs: logs, errorMessage: error) }
            guard !execution.timedOut else {
                return StoryTavernScriptResult(logs: logs, errorMessage: "脚本执行超时（已安全中止，未写入状态）。")
            }
            for mutation in mutations { mutation() }
            let injections = orderedInjectKeys.compactMap { injectedMap[$0] }
            if let id = host.sessionID {
                StoryHostPromptInjectionStore.apply(injections, removing: removedPromptIDs, sessionID: id)
            }
            return StoryTavernScriptResult(
                variableUpdates: currentVars.filter { variables[$0.key] != $0.value },
                removedVariables: removedKeys,
                localStorageUpdates: currentLS.filter { localStorage[$0.key] != $0.value },
                removedLocalStorageKeys: removedLSKeys,
                injectedPrompts: injections.map(\.content),
                logs: logs
            )
        }
    }
}
