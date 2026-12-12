import Foundation
import JavaScriptCore

public enum StoryQuickReplyEvent: String, CaseIterable, Codable, Sendable {
    case startup = "executeOnStartup"
    case newChat = "executeOnNewChat"
    case changed = "executeOnChatChange"
    case user = "executeOnUser"
    case assistant = "executeOnAi"
    case member = "executeOnGroupMemberDraft"
    case beforeGeneration = "executeBeforeGeneration"

    public var title: String {
        switch self {
        case .startup: return "进入剧场"
        case .newChat: return "新建对话"
        case .changed: return "切换对话"
        case .user: return "玩家发言"
        case .assistant: return "角色回复"
        case .member: return "选择群聊讲者"
        case .beforeGeneration: return "生成前"
        }
    }
}

public struct StoryQuickReplyDefinition: Codable, Sendable, Hashable {
    public let setName: String
    public let message: String
    public let hidden: Bool
    public let disableSend: Bool
    public let injectInput: Bool
    public let placeBeforeInput: Bool
    public let events: [StoryQuickReplyEvent]
    public let source: Data
    public internal(set) var setAttributes: Data? = nil

    public var automationID: String? {
        guard let row = (try? JSONSerialization.jsonObject(with: source)) as? [String: Any],
              let id = row["automationId"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// Older imports already contain the original trigger in their source.
    public var beforeGeneration: Bool {
        if events.contains(.beforeGeneration) { return true }
        let row = (try? JSONSerialization.jsonObject(with: source)) as? [String: Any]
        return row?["executeBeforeGeneration"] as? Bool == true
    }

    /// Keep the original button label distinct from a title or icon fallback.
    var label: String? {
        let row = (try? JSONSerialization.jsonObject(with: source)) as? [String: Any]
        return row?["label"] as? String
    }
}

public struct StoryQuickReplyPlan: Codable, Sendable, Equatable {
    public struct Message: Codable, Sendable, Equatable {
        public let kind: StoryMessageKind
        public let text: String
        public let name: String?
    }
    public let draft: String?
    public let updates: [String: String]
    public let globals: [String: String]
    public let messages: [Message]
    public let alerts: [String]
    public let requestReply: Bool
    public let unsupported: String?
    public struct Call: Codable, Equatable, Sendable {
        public let id: UUID
        public let label: String
        public let set: String
    }
    public internal(set) var calls: [Call]?

    public var needsReview: Bool {
        !globals.isEmpty || !updates.isEmpty || !messages.isEmpty || requestReply || !alerts.isEmpty || unsupported != nil
    }
}

public struct StoryQuickReplyReview: Identifiable, Sendable {
    public let id = UUID()
    public let action: StoryQuickAction
    public let baseDraft: String
    public let session: StorySession
    public let perspective: StorySession
    public let lastTurn: StoryTurn?
    public let local: [String: String]
    public let global: [String: String]
    public let plan: StoryQuickReplyPlan
    public let event: StoryQuickReplyEvent?
    public let library: [StoryQuickAction]
    let revision: Int

    public var permitsAutomaticLocalWrite: Bool {
        let granted = Set(library.filter { $0.autoApplyLocalVariables == true }.map(\.id))
        return (plan.calls ?? []).allSatisfy { granted.contains($0.id) }
            && event != nil && action.offersEventPreviews == true && action.autoApplyLocalVariables == true
            && !plan.updates.isEmpty && plan.globals.isEmpty && plan.messages.isEmpty && plan.draft == nil
            && !plan.requestReply && plan.alerts.isEmpty && plan.unsupported == nil
    }
}

public extension LibraryService {
    func previewQuickReply(_ action: StoryQuickAction, session: StorySession, turns: [StoryTurn],
                           input: String, event: StoryQuickReplyEvent? = nil,
                           library: [StoryQuickAction] = [], actingAs speaker: StorySession? = nil) async throws -> StoryQuickReplyReview {
        let perspective = speaker ?? session
        guard perspective.isSameCast(as: session) else { throw StoryTurnError.staleCount }
        if let event {
            guard action.isActive, action.offersEventPreviews == true, action.quickReply?.events.contains(event) == true else {
                throw StoryGenerationError.unsupported
            }
        }
        let snapshot = try await store.storyGenerationHistory(for: session)
        guard snapshot.turns == turns else { throw StoryTurnError.staleCount }
        let local = try await store.exportStoryVariables(sessionID: session.id).values
        let global = StoryGlobalVariablesStore.load()
        try Task.checkCancellation()
        let plan = try StoryQuickReplyProgram.preview(action, session: perspective, turns: turns, draft: input,
                                                       variables: local, globals: global, automatic: event != nil, library: library)
        return .init(action: action, baseDraft: input, session: session, perspective: perspective, lastTurn: turns.last, local: local,
                     global: global, plan: plan, event: event, library: library, revision: snapshot.revision)
    }

    func applyQuickReply(_ review: StoryQuickReplyReview) async throws -> [StoryTurn] {
        let id = review.session.id
        guard activeStoryGenerations.insert(id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(id) }
        return try await store.applyQuickReply(review)
    }
}

/// Parses data in a fresh JSContext with no network, UI or native callbacks. Only the
/// fixed interpreter below is ever evaluated as JavaScript. Input comes in as JSON data.
/// Unknown stages invalidate the entire plan, including writes from earlier stages.
public enum StoryQuickReplyProgram {
    public static func preview(_ action: StoryQuickAction, session: StorySession, turns: [StoryTurn], draft: String,
                               variables: [String: String], globals: [String: String],
                               automatic: Bool = false, library: [StoryQuickAction] = []) throws -> StoryQuickReplyPlan {
        guard let source = action.quickReply else {
            return .init(draft: action.draftText, updates: action.variableUpdates, globals: [:],
                         messages: [], alerts: [], requestReply: false, unsupported: nil)
        }
        let projected = StoryTavernChatProjection.heardIncludingOpening(turns, session: session)
        let latest = projected.last { !$0.isSystem }
        let catalog = library.compactMap { entry -> [String: Any]? in
            guard let button = entry.quickReply else { return nil }
            return ["id": entry.id.uuidString, "set": button.setName, "label": button.label ?? entry.title,
                    "scopes": (entry.activeSetScopes ?? [.global]).map(\.rawValue),
                    "script": button.message, "disableSend": button.disableSend, "injectInput": button.injectInput,
                    "placeBeforeInput": button.placeBeforeInput]
        }
        let context: [String: Any] = [
            "catalog": catalog, "id": action.id.uuidString,
            "script": source.message, "input": draft, "local": variables, "global": globals,
            "user": session.playerName, "char": session.characterName,
            "last": latest?.assistantText ?? latest?.userText ?? session.displayOpening ?? "",
            "lastID": StoryTavernChatProjection.lastMessageID(in: projected),
            "disableSend": source.disableSend, "injectInput": !automatic && source.injectInput,
            "placeBeforeInput": source.placeBeforeInput
        ]
        let data = try JSONSerialization.data(withJSONObject: context)
        guard let interpreter = JSContext()?.evaluateScript(interpreterSource),
              let result = interpreter.call(withArguments: [String(decoding: data, as: UTF8.self)]),
              result.isString, let raw = result.toString() else { throw StoryGenerationError.unsupported }
        return try JSONDecoder().decode(StoryQuickReplyPlan.self, from: Data(raw.utf8))
    }

    static let interpreterSource = #"""
    (function quickReplyPlan(json) {
        'use strict';
        const env = JSON.parse(json);
        const local = Object.assign(Object.create(null), env.local);
        const global = Object.assign(Object.create(null), env.global);
        let scoped = Object.create(null), argumentsByName = Object.create(null);
        const catalog = Array.isArray(env.catalog) ? env.catalog : [];
        const scopes = button => Array.isArray(button.scopes) ? button.scopes : ['global'];
        const active = catalog.filter(button => scopes(button).length);
        const indexedButtons = active.filter(button => scopes(button).some(scope => scope === 'global' || scope === 'chat'));
        const running = new Set(env.id ? [env.id] : []);
        const has = (map, key) => Object.prototype.hasOwnProperty.call(map, key);
        const empty = () => ({draft:null, updates:Object.create(null), globals:Object.create(null),
                              messages:[], alerts:[], calls:[], requestReply:false, unsupported:null});
        const plan = empty();
        let pipe = '';
        function unquote(value) {
            value = value.trim();
            if (value.startsWith('"') && value.endsWith('"')) {
                try { return JSON.parse(value); } catch (_) {}
            }
            if (value.startsWith("'") && value.endsWith("'")) return value.slice(1,-1).replace(/\\'/g, "'");
            return value;
        }
        function literal(raw) {
            const text = unquote(raw);
            // Validate the original expression only. Braces and pipes coming from
            // variables, chat or the draft are literal user data.
            if (text.replace(/\{\{[^{}]+\}\}/g, '').includes('{{')) throw '嵌套宏';
            return text.replace(/\{\{([^{}]+)\}\}/g, (token, key) => {
                const [verb,...args] = key.split('::');
                const name = args.join('::').trim();
                const macro = verb.trim().toLowerCase();
                const takesName = ['getvar','getglobalvar','var','arg'].includes(macro);
                if (takesName ? !name : args.length) throw token;
                switch (macro) {
                case 'pipe': return pipe;
                case 'char': return env.char;
                case 'user': return env.user;
                case 'input': return plan.draft ?? env.input;
                case 'lastmessage': return env.last;
                case 'lastmessageid': return String(env.lastID);
                case 'newline': return '\n';
                case 'space': return ' ';
                case 'getvar': return local[name] ?? '';
                case 'getglobalvar': return global[name] ?? '';
                case 'var': return scoped[name] ?? '';
                case 'arg': return argumentsByName[name] ?? argumentsByName['*'] ?? '';
                default: throw token;
                }
            });
        }
        // Quoted pipes and whole STscript closures are one token. Never feed a macro
        // expansion back through this scanner; a variable can contain arbitrary prose.
        function split(text, words) {
            let result = [], part = '', quote = '', depth = 0;
            function flush() { if (part.trim()) result.push(part.trim()); part = ''; }
            for (let i = 0; i < text.length; i++) {
                const ch = text[i];
                if (ch === '\\' && i + 1 < text.length) {
                    const next = text[++i];
                    part += next === '|' && !words && !quote && depth === 0 ? next : ch + next;
                    continue;
                }
                if (quote) { if (ch === quote) quote = ''; part += ch; continue; }
                if (ch === '"' || (ch === "'" && (!part || /[\s=]/.test(part.slice(-1))))) {
                    quote = ch; part += ch; continue;
                }
                if (ch === '{' || ch === '[') depth++;
                if (ch === '}' || ch === ']') depth--;
                if (depth < 0) throw '括号';
                if (depth === 0 && (words ? /\s/.test(ch) : ch === '|' || ch === '\n')) flush();
                else part += ch;
            }
            if (depth || quote) throw '括号或引号';
            flush();
            return result;
        }
        function compare(rule, left, right) {
            const a = Number(left), b = Number(right);
            const numeric = left.trim() && right.trim() && Number.isFinite(a) && Number.isFinite(b);
            const x = numeric ? a : left, y = numeric ? b : right;
            switch (rule.toLowerCase()) {
            case 'eq': return x === y;
            case 'neq': case 'ne': return x !== y;
            case 'gt': return x > y;
            case 'gte': return x >= y;
            case 'lt': return x < y;
            case 'lte': return x <= y;
            case 'in': return right.includes(left);
            case 'nin': return !right.includes(left);
            case 'not': return !left || /^(false|0)$/i.test(left);
            default: throw '/if';
            }
        }
        function typed(value, type) {
            if (type == null) return value;
            let n;
            switch (literal(type).trim().toLowerCase()) {
            case 'string': case 'str': return value;
            case 'number': n = Number(value); break;
            case 'int': n = parseInt(value, 10); break;
            case 'float': n = parseFloat(value); break;
            case 'boolean': case 'bool': return /^(true|1|on)$/i.test(value.trim());
            case 'null': return null;
            case 'none': case 'undefined': return undefined;
            case 'list': case 'array': {
                const result = JSON.parse(value);
                if (!Array.isArray(result)) throw 'as=array';
                return result;
            }
            case 'object': case 'dict': case 'dictionary': {
                const result = JSON.parse(value);
                if (result == null || typeof result !== 'object') throw 'as=object';
                return result;
            }
            default: throw 'as';
            }
            if (!Number.isFinite(n)) throw 'as=number';
            return n;
        }
        function indexed(map, key, named, writing, value) {
            const raw = literal(named.index);
            const numeric = !Number.isNaN(Number(raw));
            const index = numeric ? Number(raw) : raw;
            let container = JSON.parse(map[key] ?? 'null');
            if (container === null) container = numeric ? [] : Object.create(null);
            if (typeof container !== 'object') throw 'index';
            if (Array.isArray(container)) {
                if (!Number.isInteger(index) || index < 0) throw 'index';
                // Only append or replace. A sparse write could materialize an
                // unrelated amount of null elements when serialized to JSON.
                if (writing && index > container.length) throw '稀疏数组';
            }
            if (!writing) {
                if (!has(container, index)) return '';
                const item = container[index];
                return typeof item === 'object' ? JSON.stringify(item) : String(item);
            }
            Object.defineProperty(container, index, {value:typed(value,named.as), enumerable:true,
                                                      writable:true, configurable:true});
            return JSON.stringify(container);
        }
        function lookup(label) {
            const button = active.find(x => x.label === label);
            if (button) return button;
            const dot = label.indexOf('.');
            return dot < 1 ? undefined : catalog.find(x => x.set === label.slice(0,dot) && x.label === label.slice(dot + 1));
        }
        function call(button, named, byIndex) {
            if (!button) throw '找不到快捷回复';
            if (running.has(button.id)) throw '循环调用快捷回复';
            // The caller's pipe can be an argument value. Neither arguments
            // nor draft contents are interpreted as more script source.
            const args = Object.create(null);
            for (const [key,raw] of Object.entries(named)) {
                if (!key.startsWith('_') && key !== 'isAutoExecute') args[key] = literal(raw);
            }
            const oldScope = scoped, oldArgs = argumentsByName;
            running.add(button.id);
            plan.calls.push({id:button.id, set:button.set, label:button.label});
            scoped = Object.create(null);
            argumentsByName = args;
            pipe = '';
            try {
                const script = button.script;
                const input = plan.draft ?? env.input;
                if (!button.disableSend && script.trimStart().startsWith('/')) {
                    run(script);
                } else {
                    const value = literal(script);
                    plan.draft = byIndex && input && button.injectInput && !script.includes('{{input}}')
                        ? (button.placeBeforeInput ? value + ' ' + input : input + ' ' + value) : value;
                    if (!button.disableSend) plan.requestReply = true;
                }
            } finally {
                running.delete(button.id);
                scoped = oldScope;
                argumentsByName = oldArgs;
            }
        }
        function run(text) {
            const stages = split(text, false);
            for (const stage of stages) {
                if (!stage.startsWith('/')) {
                    plan.draft = plan.draft == null ? literal(stage) : plan.draft + '\n' + literal(stage);
                    continue;
                }
                const [verb,...tokens] = split(stage, true);
                if (verb === '/#' || verb === '//') continue;
                const command = verb.toLowerCase().replace(/^\/(get|set|add|inc|dec)chatvar$/, '/$1var');
                const named = Object.create(null);
                const byName = ['/run','/call','/exec'].includes(command) || verb.startsWith('/:');
                const variable = /^\/(?:(?:get|set|add|inc|dec)(?:global)?var|let|var)$/.test(command);
                const allowed = variable ? ['key','name'] : command === '/if' ? ['left','right','rule','else']
                    : command === '/sendas' ? ['name'] : [];
                if (variable && !/^\/(add|inc|dec)/.test(command)) {
                    allowed.push('index');
                    if (!command.startsWith('/get')) allowed.push('as');
                }
                while (tokens.length && /^[\w-]+=/.test(tokens[0])) {
                    const token = tokens.shift(), index = token.indexOf('=');
                    const arg = byName ? token.slice(0,index) : token.slice(0,index).toLowerCase();
                    if ((!byName && !allowed.includes(arg)) || has(named,arg)) throw command + ' ' + arg;
                    named[arg] = token.slice(index + 1);
                }
                if (byName) {
                    const target = verb.startsWith('/:') ? verb.slice(2) : '';
                    const label = literal([target, ...tokens].filter(Boolean).join(' ') || '').trim();
                    if (!label || has(scoped,label)) throw command;
                    call(lookup(label),named,false);
                    continue;
                }
                if (command === '/qr') {
                    const index = literal(tokens.join(' ')).trim();
                    if (!/^\d+$/.test(index)) throw '/qr';
                    call(indexedButtons[Number(index)],named,true);
                    continue;
                }
                if (command === '/qr-arg') {
                    const key = literal(tokens.shift() ?? '');
                    if (!key || (key.includes('*') && key !== '*') || !tokens.length) throw '/qr-arg';
                    if (!has(argumentsByName,key)) argumentsByName[key] = literal(tokens.join(' '));
                    pipe = '';
                    continue;
                }
                if (command === '/qr-set-list') {
                    const filter = literal(tokens.join(' ') || 'all');
                    if (!['all','global','chat','character'].includes(filter)) throw command;
                    const listed = filter === 'all' ? catalog : catalog.filter(x => scopes(x).includes(filter));
                    pipe = JSON.stringify(Array.from(new Set(listed.map(x=>x.set))));
                    continue;
                }
                if (command === '/qr-list') {
                    const set = literal(tokens.join(' '));
                    const found = catalog.filter(x => x.set === set);
                    if (!found.length) throw command;
                    pipe = JSON.stringify(found.map(x=>x.label));
                    continue;
                }
                if (variable && named.name != null) {
                    if (named.key != null) throw command;
                    named.key = named.name;
                }
                if (command === '/if') {
                    const resolve = raw => {
                        if (raw == null) return '';
                        if (has(scoped, raw)) return scoped[raw];
                        if (has(local, raw)) return local[raw];
                        if (has(global, raw)) return global[raw];
                        return literal(raw);
                    };
                    const chosen = compare(literal(named.rule || 'eq'),resolve(named.left),resolve(named.right))
                        ? tokens.join(' ') : named.else;
                    if (chosen) {
                        const branch = chosen.startsWith('{:') && chosen.endsWith(':}') ? chosen.slice(2,-2) : unquote(chosen);
                        if (!branch.trim().startsWith('/')) throw '/if';
                        run(branch);
                    }
                    continue;
                }
                const body = () => tokens.length ? literal(tokens.join(' ')) : pipe;
                if (variable) {
                    const map = command.includes('global') ? global : command === '/let' || command === '/var' ? scoped : local;
                    const key = literal(named.key ?? tokens.shift() ?? '');
                    if (!key.trim()) throw command;
                    let value = map[key] ?? '';
                    if (command.startsWith('/get') || (command === '/var' && !tokens.length)) {
                        if (tokens.length || named.as != null) throw command;
                        pipe = named.index == null ? value : indexed(map,key,named,false);
                        continue;
                    }
                    if (named.as != null && named.index == null) throw command + ' as';
                    if (command.startsWith('/inc') || command.startsWith('/dec') || command.startsWith('/add')) {
                        const step = !command.startsWith('/add');
                        if (step && tokens.length) throw command;
                        const extra = step ? (command.startsWith('/inc') ? '1' : '-1') : body();
                        let parsed;
                        try { parsed = JSON.parse(value); } catch (_) {}
                        if (Array.isArray(parsed)) {
                            parsed.push(step ? Number(extra) : extra);
                            value = JSON.stringify(parsed);
                        } else {
                            const a = Number(value), b = Number(extra);
                            value = Number.isFinite(a) && Number.isFinite(b) ? String(a + b) : value + extra;
                        }
                    } else value = body();
                    const stored = named.index == null ? value : indexed(map,key,named,true,value);
                    map[key] = stored;
                    if (map !== scoped) (map === global ? plan.globals : plan.updates)[key] = stored;
                    pipe = value;
                    continue;
                }
                switch (command) {
                case '/pass': case '/return': pipe = body(); if (command === '/return') return; break;
                case '/echo': pipe = body(); plan.alerts.push(pipe); break;
                case '/setinput': case '/setinputtext': plan.draft = pipe = body(); break;
                case '/appendinput': plan.draft = pipe = (plan.draft ?? env.input) + body(); break;
                case '/trigger': if (tokens.length) throw command; plan.requestReply = true; break;
                case '/send': case '/sendas': case '/narrator': case '/sys': case '/comment': {
                    const name = command === '/sendas' ? literal(named.name ?? tokens.shift() ?? '') : null;
                    const kind = command === '/send' ? 'user' : command === '/sendas' ? 'assistant'
                        : command === '/comment' ? 'system' : 'narrator';
                    const content = body();
                    if (!content.trim() || (kind === 'assistant' && !name)) throw command;
                    plan.messages.push({kind, text:content, name});
                    pipe = content;
                    break;
                }
                default: throw command;
                }
            }
        }
        try {
            const script = env.script;
            if (!env.disableSend && script.trimStart().startsWith('/')) {
                run(script);
                if (plan.draft == null && !plan.requestReply && !plan.messages.length && !plan.alerts.length &&
                    !Object.keys(plan.updates).length && !Object.keys(plan.globals).length && pipe) plan.draft = pipe;
            } else plan.draft = literal(script);
            if (env.injectInput && env.input && plan.draft != null && !script.includes('{{input}}')) {
                plan.draft = env.placeBeforeInput ? plan.draft + ' ' + env.input : env.input + ' ' + plan.draft;
            }
            if (plan.draft != null && !env.disableSend && !script.trimStart().startsWith('/')) plan.requestReply = true;
            return JSON.stringify(plan);
        } catch (e) {
            const failed = empty();
            failed.draft = env.script;
            failed.unsupported = typeof e === 'string' ? e : '脚本格式';
            return JSON.stringify(failed);
        }
    })
    """#
}
