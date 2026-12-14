import Foundation

/// A declaration describes what the model can return. Only the handlers
/// selected for this particular request can run. Never persist this plan.
public struct StoryTurnToolPolicy: Sendable {
    public struct Decision: Sendable {
        public let outcome: StoryVirtualResponseParser.Outcome
        public let formatted: Set<String>
        public let owner: StoryRequestDiagnostic.Owner?
        public let textOnly: Bool
    }

    private typealias Object = [String: Any]
    private let original: Data
    private let final: Data
    private let names: Set<String>
    private let native: Set<String>
    private let scripts: Set<String>
    private let conflicts: Set<String>
    private let wrappers: [String: String]
    private let disabled: Bool
    private let forced: String?
    private let required: Bool
    private let originalRequired: Bool

    public var nonNativeNames: Set<String> { names.subtracting(native) }
    public var mayCall: Bool { !disabled && !names.isEmpty }

    private static func reject(_ code: StoryRequestDiagnostic.Code, _ trace: StoryRequestTrace?) -> StoryModelTransportError {
        trace?.fail(.tools, code)
        return .unsupportedTools
    }

    public init(original: Data, final: Data, native: Set<String>, registered: Set<String>,
                collisions: Set<String> = [], formatOnly: Set<String> = [],
                trace: StoryRequestTrace? = nil) throws {
        guard let input = try? JSONSerialization.jsonObject(with: original) as? Object,
              let body = try? JSONSerialization.jsonObject(with: final) as? Object,
              let prior = try? StoryChatToolWire(input), let wire = try? StoryChatToolWire(body) else {
            throw Self.reject(.selection, trace)
        }
        func target(_ wire: StoryChatToolWire) throws -> String? {
            guard let choice = wire.choice else { return nil }
            if let mode = choice as? String {
                guard mode == "none" || mode == "auto" || (!wire.legacy && mode == "required") else {
                    throw Self.reject(.selection, trace)
                }
                return nil
            }
            guard let entry = choice as? Object, wire.legacy || entry["type"] == nil || entry["type"] as? String == "function",
                  let fn = wire.legacy ? Optional(entry) : entry["function"] as? Object,
                  let name = fn["name"] as? String, !name.isEmpty else { throw Self.reject(.selection, trace) }
            return name
        }
        let before = try target(prior), selected = try target(wire)
        let declared = Set((wire.declared ?? []).compactMap { $0["name"] as? String })
        let off = prior.choice as? String == "none" || wire.choice as? String == "none"
        let mandatory = before != nil || prior.choice as? String == "required"
        let needsCall = mandatory || selected != nil || wire.choice as? String == "required"
        let ambiguous = collisions.union(native.intersection(registered))
        if off { trace?.tools(.disabled) }
        guard !(off && needsCall), !needsCall || !declared.isEmpty,
              before == nil || before == selected,
              prior.choice as? String != "required" || selected != nil || wire.choice as? String == "required" else {
            throw Self.reject(.selection, trace)
        }
        if let selected {
            guard declared.contains(selected) else { throw Self.reject(.undeclared, trace) }
            if ambiguous.contains(selected) {
                trace?.tools(.conflict)
                throw Self.reject(.ambiguous, trace)
            }
        }
        var wrappers: [String: String] = [:]
        for entry in wire.declared ?? [] {
            guard let name = entry["name"] as? String, let schema = entry["parameters"] as? Object else { continue }
            // Only an explicitly enabled formatter may consume this form. A
            // dynamically named function is never made executable by its schema.
            if formatOnly.contains(name), !native.contains(name), !registered.contains(name),
               schema["type"] as? String == "object",
               let fields = schema["properties"] as? [String: Object], fields.count == 1,
               let field = fields.first, field.value["type"] as? String == "string",
               schema["required"] as? [String] == [field.key] {
                wrappers[name] = field.key
            }
        }
        self.original = original
        self.final = final
        self.native = native.intersection(StoryToolCoordinationGuard.nativeToolNames(fromBody: original))
        self.scripts = registered
        self.names = declared
        self.conflicts = ambiguous
        self.wrappers = wrappers
        self.disabled = off
        self.forced = selected
        self.required = needsCall
        self.originalRequired = mandatory
    }

    public func resolve(_ reply: StoryVirtualResponseParser.Outcome, restored: Bool = false,
                        trace: StoryRequestTrace? = nil) throws -> Decision {
        let calls = reply.toolCalls
        guard !calls.isEmpty else {
            // A wrapper introduced by a fetch hook may already have been
            // consumed by that hook. It cannot waive a native forced choice.
            guard !required || (restored && !originalRequired) else { throw Self.reject(.selection, trace) }
            if restored { trace?.tools(.restored) }
            return .init(outcome: reply, formatted: [], owner: restored ? .restored : nil, textOnly: false)
        }
        func preserveIndependentAnswer(owner: StoryRequestDiagnostic.Owner, reason: StoryRequestDiagnostic.Code) throws -> Decision {
            trace?.tools(owner)
            let answer = StoryThinkingExtractor.extract(from: reply.text, allowUnclosed: true).prose
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !required, !answer.isEmpty, !answer.hasPrefix("{"), !StoryVirtualResponseParser.isArrayPayload(answer),
                  !calls.contains(where: { $0.arguments.trimmingCharacters(in: .whitespacesAndNewlines) == answer }) else {
                throw Self.reject(reason, trace)
            }
            trace?.fail(.tools, .savedTextOnly)
            return .init(outcome: .init(text: reply.text, toolCalls: []), formatted: [], owner: owner, textOnly: true)
        }
        guard !disabled else { return try preserveIndependentAnswer(owner: .disabled, reason: .toolsOff) }
        guard calls.allSatisfy({ names.contains($0.name) }) else {
            return try preserveIndependentAnswer(owner: .unknown, reason: .undeclared)
        }
        guard calls.allSatisfy({ forced == nil || forced == $0.name }) else { throw Self.reject(.selection, trace) }
        func invalidBatch() throws -> Decision {
            let offered = Set(calls.map(\.name))
            let owner: StoryRequestDiagnostic.Owner
            if !offered.isDisjoint(with: conflicts) { owner = .conflict }
            else if offered.isSubset(of: native) { owner = .native }
            else if offered.isSubset(of: scripts) { owner = .script }
            else if offered.isSubset(of: wrappers.keys) { owner = .wrapper }
            else if offered.isSubset(of: native.union(scripts).union(wrappers.keys)) { owner = .mixed }
            else { owner = .unknown }
            return try preserveIndependentAnswer(owner: owner, reason: .invalidArguments)
        }
        let arguments: [String: Object]
        do { arguments = try StoryToolCoordinationGuard.checkedArguments(calls, in: final, originalBody: original) }
        catch { return try invalidBatch() }

        var formatted = Set<String>()
        var hasNative = false, hasScript = false, unknown = false, ambiguous = false
        for call in calls {
            guard let args = arguments[call.id] else { return try invalidBatch() }
            if conflicts.contains(call.name) { ambiguous = true }
            else if native.contains(call.name) { hasNative = true }
            else if scripts.contains(call.name) { hasScript = true }
            else if let key = wrappers[call.name], args.count == 1,
                    let text = args[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                formatted.insert(call.name)
            } else { unknown = true }
        }
        if ambiguous || unknown || (hasNative && (hasScript || !formatted.isEmpty)) {
            let owner: StoryRequestDiagnostic.Owner = ambiguous ? .conflict : (unknown ? .unknown : .mixed)
            // A native continuation cannot atomically commit a JavaScript action.
            // Never infer prose from arguments or run a subset of this batch.
            return try preserveIndependentAnswer(owner: owner,
                reason: ambiguous ? .ambiguous : (unknown ? .unregistered : .conflictingBatch))
        }
        let owner: StoryRequestDiagnostic.Owner = hasNative ? .native :
            (formatted.isEmpty ? .script : (hasScript ? .mixed : .wrapper))
        trace?.tools(owner)
        return .init(outcome: reply, formatted: formatted, owner: owner, textOnly: false)
    }
}
