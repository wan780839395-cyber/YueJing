import Foundation

public struct StoryPresetDependencyReport: Sendable, Equatable {
    public struct Settings: Sendable, Equatable {
        public let master, toolMode, virtualBridge, externalNetwork, renderBlocks, interactiveBridge: Bool
        public init(master: Bool, toolMode: Bool, virtualBridge: Bool, externalNetwork: Bool,
                    renderBlocks: Bool, interactiveBridge: Bool) {
            self.master = master
            self.toolMode = toolMode
            self.virtualBridge = virtualBridge
            self.externalNetwork = externalNetwork
            self.renderBlocks = renderBlocks
            self.interactiveBridge = interactiveBridge
        }
    }

    public enum Kind: String, Sendable, CaseIterable {
        case helper, script, nativeHook, template, command, toolCode, toolForm, toolReference
        case finalRequest, output, formatter, display
    }

    public enum Trigger: String, Sendable, CaseIterable {
        case boot, beforePrompt, interval, manual, toolCall, request, reply, toolResult, rendering
    }

    public enum Gate: String, Sendable, CaseIterable {
        case disabled, manualOnly, autoOff, masterOff, noModel, noApproval, noTiming, noHandler
        case presetRegexNotAllowed
        case invalidTool, toolModeOff, directTransport, renderingOff, interactionOff, processorOff, missingScript
    }

    public struct Item: Sendable, Equatable, Identifiable {
        public let kind: Kind
        public let index: Int
        public var id: String { kind.rawValue + "-" + String(index) }
        public internal(set) var triggers: Set<Trigger> = []
        public internal(set) var gates: Set<Gate> = []
        public internal(set) var interval: StoryPresetInterval?
        public internal(set) var scan = StoryPresetScriptScan()
        public internal(set) var scriptDataCount = 0
        public internal(set) var buttonCount = 0
        public internal(set) var hasFallbackForm = false
        public internal(set) var requiresModelBinding = false
        public internal(set) var assignedModel = false
        public internal(set) var automaticModelCallsAllowed = false
        public internal(set) var isButton = false
        public internal(set) var startsWithPreset = false
        public internal(set) var hasGzipWrapper = false
        public var automaticCandidate: Bool { gates.isEmpty && !triggers.subtracting([.manual]).isEmpty }
        public var needsReview: Bool {
            !gates.subtracting([.disabled, .manualOnly, .autoOff]).isEmpty || !scan.unmappedCalls.isEmpty
                || hasGzipWrapper || !scan.writeScopes.isEmpty || scan.hasIncompleteSyntax
                || scan.libraryNames.contains { !StoryTavernLibrary.providesInHost($0) }
                || !scan.dependencies.isDisjoint(with: [
                    .unknownModule, .remoteModule, .pluginService, .dynamicCode, .parentFrame
                ])
        }
    }

    public let settings: Settings
    public let helperVariableCount: Int
    public let otherEnabledProcessors: Int
    public let logUploadNotice: StoryPresetLogUploadNotice?
    public let items: [Item]
    public var triggerCounts: [Trigger: Int] {
        var totals: [Trigger: Int] = [:]
        for item in items {
            for trigger in item.triggers { totals[trigger, default: 0] += 1 }
        }
        return totals
    }
    public var dependencyCounts: [StoryPresetScriptScan.Dependency: Int] {
        var totals: [StoryPresetScriptScan.Dependency: Int] = [:]
        for item in items {
            for dependency in item.scan.dependencies { totals[dependency, default: 0] += 1 }
        }
        return totals
    }

    /// Nonisolated async entry so the inspector's view task scans outside the main actor.
    /// The input is the selected, edited projection. The opaque import archive stays closed.
    public static func analyze(_ preset: StoryPresetVersion, settings: Settings) async throws -> Self {
        try Task.checkCancellation()
        var items = [Item]()
        for (index, task) in preset.scheduledTasks.enumerated() {
            try Task.checkCancellation()
            items.append(inspect(task, index: index, settings: settings))
        }
        let bindings = StoryTavernHostData.object(preset.toolBindingsJSON)
        for (index, key) in bindings.keys.sorted().enumerated() {
            try Task.checkCancellation()
            let row = bindings[key] as? [String: Any] ?? [:]
            let form = row["form"] as? [String: Any] ?? [:]
            let code = body(row["code"]), action = body(form["actionBody"])
            var item = Item(kind: !code.isEmpty ? .toolCode : !action.isEmpty ? .toolForm : .toolReference, index: index)
            item.triggers.insert(.toolCall)
            item.hasFallbackForm = !code.isEmpty && !action.isEmpty
            let selected = code.isEmpty ? action + "\n" + body(form["formatMessageBody"]) : code
            item.scan = StoryPresetScriptScan.analyze(selected)
            if row["enabled"] as? Bool != true { item.gates.insert(.disabled) }
            if row["valid"] as? Bool == false { item.gates.insert(.invalidTool) }
            if item.kind == .toolReference { item.gates.insert(.noHandler) }
            applyBridgeGates(to: &item, settings: settings, forTools: true)
            items.append(item)
        }
        let processors = StoryTavernHostData.object(preset.spresetJSON)
        let final = processors["FinalRequestProcessing"] as? [String: Any]
        let output = processors["OutputPreprocessing"] as? [String: Any]
        let formatter = output?["toolCallFormatter"] as? [String: Any]
        func processor(_ row: [String: Any]?, kind: Kind, trigger: Trigger) {
            guard let row else { return }
            let script = body(row["script"])
            var item = Item(kind: kind, index: 0)
            item.triggers.insert(trigger)
            if row["enabled"] as? Bool != true { item.gates.insert(.disabled) }
            if script.isEmpty { item.gates.insert(.missingScript) }
            if kind == .formatter && (output?["enabled"] as? Bool != true || output?["consumeToolCalls"] as? Bool != true) {
                item.gates.insert(.processorOff)
            }
            item.scan = StoryPresetScriptScan.analyze(script)
            applyBridgeGates(to: &item, settings: settings, forTools: kind == .formatter)
            items.append(item)
        }
        processor(final, kind: .finalRequest, trigger: .request)
        processor(output, kind: .output, trigger: .reply)
        processor(formatter, kind: .formatter, trigger: .toolResult)
        let other = processors.filter { name, value in
            !["FinalRequestProcessing", "OutputPreprocessing", "ChatSquash"].contains(name)
                && (value as? [String: Any])?["enabled"] as? Bool == true
        }
        for (index, rule) in preset.regexRules.enumerated() where rule.stages.contains(.display) {
            try Task.checkCancellation()
            if var item = display(rule, index: index, settings: settings) {
                if preset.presetRegexAuthorization != true { item.gates.insert(.presetRegexNotAllowed) }
                items.append(item)
            }
        }
        try Task.checkCancellation()
        return .init(settings: settings, helperVariableCount: StoryTavernHostData.object(preset.helperVariablesJSON).count,
                     otherEnabledProcessors: other.count, logUploadNotice: preset.logUploadNotice, items: items)
    }

    private static func body(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func applyBridgeGates(to item: inout Item, settings: Settings, forTools: Bool) {
        if !settings.master { item.gates.insert(.masterOff) }
        if !settings.virtualBridge { item.gates.insert(.directTransport) }
        if forTools && !settings.toolMode { item.gates.insert(.toolModeOff) }
    }

    private static func inspect(_ task: StoryPresetScheduledTask, index: Int, settings: Settings) -> Item {
        let native = task.hasLiteralNativeHook
        let helper = task.helperScriptJSON != nil
        let kind: Kind
        if native { kind = .nativeHook }
        else if helper { kind = .helper }
        else if task.usesBrowserHost { kind = .script }
        else { kind = task.scaffold.isEmpty ? .command : .template }
        var item = Item(kind: kind, index: index)
        item.requiresModelBinding = task.requiresModelBinding
        item.assignedModel = task.assignedProfileID != nil
        item.automaticModelCallsAllowed = task.automaticModelCallsAllowed
        item.startsWithPreset = task.presetStart
        item.isButton = task.buttonActivated
        if task.disabled { item.gates.insert(.disabled) }
        if !task.autoEnabled { item.gates.insert(.autoOff) }
        if !settings.master { item.gates.insert(.masterOff) }
        if helper {
            item.hasGzipWrapper = task.commands.contains("DecompressionStream") && task.commands.contains("H4sI")
            let data = StoryTavernHostData.object(task.helperScriptJSON)
            item.scriptDataCount = (data["data"] as? [String: Any])?.count ?? 0
            let buttons = data["button"] as? [String: Any]
            item.buttonCount = (buttons?["buttons"] as? [Any])?.count ?? 0
        }
        if task.usesBrowserHost {
            item.scan = .analyze(task.commands, rewriteTaskImports: true)
            if item.scriptDataCount > 0 { item.scan.dependencies.insert(.scriptData) }
            if let start = task.commands.range(of: "<<taskjs>>", options: .caseInsensitive) {
                let suffix = String(task.commands[start.upperBound...])
                let close = suffix.range(of: "<</taskjs>>", options: [.backwards, .caseInsensitive])
                if close == nil { item.scan.hasIncompleteSyntax = true }
                if suffix[..<(close?.lowerBound ?? suffix.endIndex)].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    item.gates.insert(.missingScript)
                }
            }
        }
        if native {
            item.triggers.insert(.beforePrompt)
            return item
        }
        if kind == .template, !task.permitsScheduledModelCall, !task.automaticModelCallsAllowed {
            item.gates.insert(.noApproval)
        }
        if task.requiresModelBinding {
            if task.assignedProfileID == nil { item.gates.insert(.noModel) }
            if !task.automaticModelCallsAllowed { item.gates.insert(.noApproval) }
        }
        if kind == .command {
            item.gates.insert(.noHandler)
            return item
        }
        item.triggers.insert(.manual)
        if task.startsBrowserWithHost {
            item.triggers.insert(.boot)
        }
        if let interval = task.messageInterval {
            item.interval = interval
            item.triggers.insert(.interval)
        }
        if item.triggers == [.manual] {
            item.gates.insert(task.buttonActivated || task.interval == 0 ? .manualOnly : .noTiming)
        }
        return item
    }

    private static let html = try! NSRegularExpression(pattern: #"(?i)<(?:script|html|button|iframe|div|section|style|svg|table)\b"#)
    private static let scripts = try! NSRegularExpression(pattern:
        #"(?is)<script\b([^>]*)>(.*?)(?:</script\s*>|\z)|\bon[a-z]+\s*=\s*(?:"([^"]*)"|'([^']*)')"#)

    private static func display(_ rule: StoryRegexRule, index: Int, settings: Settings) -> Item? {
        let text = rule.replacement, ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let executable = scripts.matches(in: text, range: all)
        guard !executable.isEmpty || html.firstMatch(in: text, range: all) != nil else { return nil }
        var snippets = [String](), hasSource = false
        for match in executable {
            if match.range(at: 1).location != NSNotFound {
                let attributes = ns.substring(with: match.range(at: 1))
                if attributes.range(of: #"(?i)\bsrc\s*="#, options: .regularExpression) != nil { hasSource = true }
            }
            for group in 2...4 where match.range(at: group).location != NSNotFound {
                snippets.append(ns.substring(with: match.range(at: group)))
            }
        }
        var item = Item(kind: .display, index: index)
        item.triggers.insert(.rendering)
        item.scan = .analyze(snippets.joined(separator: "\n"))
        item.scan.dependencies.insert(.dom)
        if hasSource { item.scan.dependencies.insert(.unknownModule) }
        if !rule.enabled { item.gates.insert(.disabled) }
        if !settings.renderBlocks { item.gates.insert(.renderingOff) }
        if !settings.interactiveBridge && !executable.isEmpty { item.gates.insert(.interactionOff) }
        return item
    }
}
