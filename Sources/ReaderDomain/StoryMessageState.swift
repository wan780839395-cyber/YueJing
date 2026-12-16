import Foundation
import JavaScriptCore

/// An optional native view of explicit, complete updates in a saved reply.
/// The state is always a message variable, never a global/chat variable.
/// A plugin-authored current value is authoritative. Never replay a delta
/// on top of that value, even when the same panel is opened repeatedly.
public struct StoryMessageState: Sendable {
    public struct Change: Decodable, Sendable, Identifiable {
        public let id: Int
        public let operation: String
        public let path: String
        public let before: String?
        public let after: String?
    }

    public let turn: StoryTurn
    public let data: String
    public let userData: String
    public let choices: [String]
    public let baseSequence: Int?
    public let changes: [Change]
    public let warning: String?
    public let hasCurrentState: Bool
    public var canSave: Bool { proposal != nil }
    let sessionID: UUID
    let revision: Int
    let proposal: Data?

    static func make(sessionID: UUID, revision: Int, turn: StoryTurn, turns: [StoryTurn]) throws -> Self {
        guard !turn.isSystem, turns.last(where: { $0.id == turn.id }) == turn else { throw StoryTurnError.staleCount }
        var variables = turn.messageVariables(isUser: false)
        let user = turn.messageVariables(isUser: true)
        let current = variables["stat_data"] != nil
        func pretty(_ value: [String: Any]) throws -> String {
            guard !value.isEmpty else { return "{}" }
            let bytes = try JSONSerialization.data(withJSONObject: value,
                options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
            return String(decoding: bytes, as: UTF8.self)
        }
        var previous = user["stat_data"]
        var previousSequence: Int? = previous != nil ? turn.sequence : nil
        if previous == nil {
            for earlier in turns.reversed() where earlier.sequence < turn.sequence && !earlier.isSystem {
                try Task.checkCancellation()
                previous = earlier.messageVariables(isUser: false)["stat_data"]
                    ?? earlier.messageVariables(isUser: true)["stat_data"]
                if previous != nil {
                    previousSequence = earlier.sequence
                    break
                }
            }
        }
        let prose = StoryThinkingExtractor.extract(from: turn.assistantText ?? "", allowUnclosed: true).prose
        let choices = StoryActionSuggestions.extractSmallBlock(from: prose).choices
        let patch = StoryMessagePatch.blocks(in: turn.assistantText ?? "")
        var changes: [Change] = []
        var proposal: Data?
        var warning: String?
        if !patch.isEmpty {
            do {
                let result = try StoryMessagePatch.evaluate(patch, against: previous ?? [String: Any]())
                changes = result.changes
                if !current, !changes.isEmpty {
                    variables["stat_data"] = try JSONSerialization.jsonObject(with: Data(result.state.utf8))
                    proposal = try StoryChatJSONL.bytes(variables)
                }
            } catch {
                warning = "这条回复中的变更无法按已有状态完整还原。请核对上一条状态、路径和数据类型，或交给原插件处理。"
            }
        }
        return Self(turn: turn, data: try pretty(turn.messageVariables(isUser: false)), userData: try pretty(user),
                    choices: choices, baseSequence: previousSequence, changes: changes, warning: warning,
                    hasCurrentState: current, sessionID: sessionID, revision: revision, proposal: proposal)
    }
}

public extension LibraryService {
    func reviewStoryMessageState(session: StorySession, expected: StoryTurn) async throws -> StoryMessageState {
        let history = try await store.storyGenerationHistory(for: session)
        return try StoryMessageState.make(sessionID: session.id, revision: history.revision, turn: expected, turns: history.turns)
    }

    func applyStoryMessageState(_ review: StoryMessageState) async throws -> StoryTurn {
        guard let proposal = review.proposal, !review.hasCurrentState else { throw StoryTurnError.invalidAction }
        guard !activeStoryGenerations.contains(review.sessionID) else { throw StoryGenerationError.busy }
        return try await store.replaceStoryMessageVariables(sessionID: review.sessionID, expected: review.turn,
            isUser: false, variablesJSON: proposal, expectedRevision: review.revision)
    }
}

enum StoryMessagePatch {
    struct Result: Decodable {
        let changes: [StoryMessageState.Change]
        let state: String
    }

    private static let comments = try! NSRegularExpression(pattern: #"(?s)<!--.*?(?:-->|\z)|<(?:code|pre)\b[^>]*>.*?(?:</(?:code|pre)\s*>|\z)"#, options: .caseInsensitive)
    private static let block = try! NSRegularExpression(pattern: #"(?is)<(UpdateVariable|JSONPatch|json_patch)\b[^>]*>(.*?)</\1\s*>"#)
    private static let analysis = try! NSRegularExpression(pattern: #"(?is)^\s*<(Analyze|Analysis)\b[^>]*>.*?</\1\s*>"#)
    private static let inner = try! NSRegularExpression(pattern: #"(?is)^\s*<(JSONPatch|json_patch)\b[^>]*>(.*?)</\1\s*>\s*$"#)

    /// Opaque HTML, examples in fenced code and private reasoning are not state updates.
    static func blocks(in raw: String) -> [String] {
        let prose = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true).prose
        return StoryFrontendBlockParser.literalProse(in: prose).flatMap(parseBlocks)
    }

    private static func parseBlocks(_ prose: String) -> [String] {
        let text = prose as NSString
        let opaque = comments.matches(in: prose, range: NSRange(location: 0, length: text.length))
        var result: [String] = []
        for match in block.matches(in: prose, range: NSRange(location: 0, length: text.length)) {
            // An example can contain a patch, and a patch can itself contain
            // literal markup. Only the former starts inside an opaque range.
            if opaque.contains(where: { NSLocationInRange(match.range.location, $0.range) }) { continue }
            var cleaned = text.substring(with: match.range(at: 2))
            guard text.substring(with: match.range(at: 1)).lowercased() == "updatevariable" else {
                result.append(cleaned)
                continue
            }
            // Strip only leading commentary in a wrapper. A tag in a JSON
            // string is part of the value and may not be silently rewritten.
            while let prefix = analysis.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) {
                cleaned = (cleaned as NSString).substring(from: NSMaxRange(prefix.range))
            }
            if let m = inner.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) {
                result.append((cleaned as NSString).substring(with: m.range(at: 2)))
            } else {
                result.append(cleaned)
            }
        }
        return result
    }

    static func evaluate(_ blocks: [String], against state: Any) throws -> Result {
        let input = try JSONSerialization.data(withJSONObject: ["blocks": blocks, "base": state])
        guard input.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        guard let context = JSContext(), let engine = context.evaluateScript(source),
              let result = engine.call(withArguments: [String(decoding: input, as: UTF8.self), StoryBuffer.maxBytes]),
              result.isString, let raw = result.toString(), raw.utf8.count <= StoryBuffer.maxBytes
        else { throw StoryTurnError.invalidAction }
        return try JSONDecoder().decode(Result.self, from: Data(raw.utf8))
    }

    // No imported source is evaluated. The only input is JSON, and no bridge
    // exposes network, filesystem, model calls or mutation outside this context.
    static let source = #"""
    (function statePreview(json,capacity) {
        'use strict';
        // Charge the result actually sent over the native JSON bridge. In particular,
        // repeated copies of the root must stop before building an unbounded tree.
        let remaining = capacity;
        function charge(text) {
            for (const c of text) {
                const n=c.codePointAt(0);
                remaining -= n<128 ? 1 : n<2048 ? 2 : n<65536 ? 3 : 4;
                if (remaining<0) throw new Error('Preview buffer');
            }
        }
        function representable(n) {
            return Number.isFinite(n) && (!Number.isInteger(n) || Number.isSafeInteger(n));
        }
        function read(text) {
            return JSON.parse(text,(_,v)=>{
                if (typeof v==='number' && !representable(v)) throw new Error('Numeric precision');
                return v;
            });
        }
        const input = read(json);
        let root = input.base;
        const changes = [];
        const own = (obj,key) => Object.prototype.hasOwnProperty.call(obj,key);
        const object = v => v !== null && typeof v === 'object';
        const valid = ok => { if (!ok) throw new Error('Invalid patch'); };
        function pointer(path) {
            valid(typeof path === 'string');
            if (path === '') return [];
            valid(path.startsWith('/') && !/~(?![01])/.test(path));
            return path.slice(1).split('/').map(key => key.replace(/~1/g,'/').replace(/~0/g,'~'));
        }
        function keyFor(parent, key, append) {
            valid(object(parent));
            if (!Array.isArray(parent)) return key;
            if (append && key === '-') return parent.length;
            valid(/^(0|[1-9][0-9]*)$/.test(key));
            const index = Number(key);
            valid(Number.isSafeInteger(index) && index >= 0 && (append ? index <= parent.length : index < parent.length));
            return index;
        }
        function get(parts) {
            let value = root;
            for (const part of parts) {
                const key = keyFor(value,part,false);
                valid(own(value,key));
                value = value[key];
            }
            return value;
        }
        function same(a,b) {
            if (a === b) return true;
            if (!object(a) || !object(b) || Array.isArray(a) !== Array.isArray(b)) return false;
            const keys = Object.keys(a);
            return keys.length === Object.keys(b).length && keys.every(k => own(b,k) && same(a[k],b[k]));
        }
        function edit(op, path, parts, value) {
            const insert = op === 'add' || op === 'insert';
            const parent = parts.length ? get(parts.slice(0,-1)) : null;
            const key = parts.length ? keyFor(parent,parts[parts.length-1],insert) : '';
            const exists = !parts.length || own(parent,key);
            valid(insert || exists);
            let previous = !parts.length ? root : exists ? parent[key] : undefined;
            if (op === 'test') { valid(same(previous,value)); return; }
            if (op === 'remove') {
                valid(parts.length > 0);
                if (Array.isArray(parent)) parent.splice(key,1);
                else delete parent[key];
                value = undefined;
            } else {
                valid(value !== undefined);
                if (op === 'delta') {
                    valid(Number.isFinite(previous) && Number.isFinite(value));
                    value += previous;
                    valid(representable(value));
                } else valid(insert || op === 'replace');
                if (!parts.length) root = value;
                else if (insert && Array.isArray(parent)) {
                    previous = undefined;
                    parent.splice(key,0,value);
                } else {
                    if (op === 'insert') valid(!exists);
                    Object.defineProperty(parent,key,{value,configurable:true,enumerable:true,writable:true});
                }
            }
            if (!same(previous,value)) {
                const change={id:changes.length,operation:op,path,before:JSON.stringify(previous),after:JSON.stringify(value)};
                charge(JSON.stringify(change));
                changes.push(change);
            }
        }
        for (const raw of input.blocks) {
            let items = read(raw);
            if (!Array.isArray(items) && Array.isArray(items?.json_patch)) items=items.json_patch;
            valid(Array.isArray(items));
            for (const item of items) {
                valid(object(item) && !Array.isArray(item));
                const path = pointer(item.path);
                if (item.op === 'move' || item.op === 'copy') {
                    const from = pointer(item.from);
                    const value = get(from);
                    if (item.op === 'move') {
                        if (item.from === item.path) continue;
                        valid(!(from.length < path.length && from.every((k,i)=>k === path[i])));
                        edit('remove',item.from,from);
                    }
                    let copied = value;
                    if (item.op==='copy') {
                        const encoded = JSON.stringify(value);
                        if (encoded.length>remaining) throw new Error('Preview buffer');
                        copied = JSON.parse(encoded);
                    }
                    edit('add',item.path,path,copied);
                } else {
                    edit(item.op,item.path,path,item.value);
                }
            }
        }
        valid(object(root));
        const state = JSON.stringify(root);
        charge(JSON.stringify(state));
        return JSON.stringify({changes,state});
    })
    """#
}
