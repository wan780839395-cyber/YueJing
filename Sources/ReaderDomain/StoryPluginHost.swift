import CryptoKit
import Foundation

/// Describes an editable draft or branch-local variable changes; it does not submit a turn.
public struct StoryQuickAction: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var title: String
    public var draftText: String?
    public var variableUpdates: [String: String]
    public var quickReply: StoryQuickReplyDefinition?
    /// Set only by a local choice, never decoded from the imported set's trigger flags.
    public var offersEventPreviews: Bool?
    public var autoApplyLocalVariables: Bool?
    public var showInComposer: Bool?
    /// Only the runtime projection has scopes. A saved button carries no linkage or authority.
    var activeSetScopes: [StoryQuickReplyScope]?
    public var isActive: Bool { activeSetScopes?.isEmpty != true }
    public var isVisible: Bool { isActive && (showInComposer ?? !(quickReply?.hidden ?? false)) }

    private enum CodingKeys: String, CodingKey {
        case id, title, draftText, variableUpdates, quickReply, offersEventPreviews, autoApplyLocalVariables, showInComposer
    }

    public init(id: UUID = UUID(), title: String, draftText: String? = nil, variableUpdates: [String: String] = [:]) {
        self.id = id
        self.title = title
        self.draftText = draftText
        self.variableUpdates = variableUpdates
    }

    /// Keep the original reply and flags, plus a literal fallback for old draft-only callers.
    public static func importSillyTavernQuickRepliesJSON(_ data: Data) throws -> [Self] {
        typealias Object = [String: Any]
        let raw = try JSONSerialization.jsonObject(with: data)
        let wrapped = (raw as? Object)?["quickReplyPresets"] as? [Object]
        let exports = wrapped ?? (raw as? [Object]) ?? (raw as? Object).map { [$0] } ?? []
        guard !exports.isEmpty else { throw StoryGenerationError.unsupported }
        return try exports.flatMap { rawSet -> [Self] in
            let set = try normalizedReplySet(rawSet)
            guard let list = set["qrList"] as? [Object] else { throw StoryGenerationError.unsupported }
            let attributes = StoryTavernHostData.sanitized(set.filter {
                !["qrList", "quickReplySlots", "name", "version", "disableSend", "placeBeforeInput", "injectInput"].contains($0.key)
            })
            let stored = attributes.isEmpty ? nil : try JSONSerialization.data(withJSONObject: attributes, options: [.sortedKeys])
            return try list.enumerated().map { index, row in
                guard let message = row["message"] as? String else { throw StoryGenerationError.unsupported }
                let title = [row["label"], row["title"], row["icon"]].compactMap { $0 as? String }
                    .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "快捷回复 \(index + 1)"
                var definition = StoryQuickReplyDefinition(
                    setName: set["name"] as? String ?? "", message: message,
                    hidden: row["isHidden"] as? Bool == true, disableSend: set["disableSend"] as? Bool == true,
                    injectInput: set["injectInput"] as? Bool == true, placeBeforeInput: set["placeBeforeInput"] as? Bool == true,
                    events: StoryQuickReplyEvent.allCases.filter { row[$0.rawValue] as? Bool == true },
                    source: try JSONSerialization.data(withJSONObject: StoryTavernHostData.sanitized(row), options: [.sortedKeys]))
                definition.setAttributes = stored
                var result = literalFallback(message, title: title)
                result.quickReply = definition
                return result
            }
        }
    }

    private static func literalFallback(_ message: String, title: String) -> Self {
        var updates: [String: String] = [:]
        var draft: [String] = []
        for line in message.components(separatedBy: "\n") {
            var text: [String] = []
            for part in line.components(separatedBy: "|") {
                let words = part.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                if words.count == 3, words[0] == "/setvar" {
                    let key = words[1].hasPrefix("key=") ? words[1].dropFirst(4) : words[1]
                    if !key.isEmpty {
                        updates[String(key)] = words[2].trimmingCharacters(in: .whitespacesAndNewlines)
                        continue
                    }
                }
                text.append(part)
            }
            if !text.isEmpty { draft.append(text.joined(separator: "|")) }
        }
        let output = updates.isEmpty ? message : draft.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(title: title, draftText: output.isEmpty ? nil : output, variableUpdates: updates)
    }
}

/// Trusted native hooks, invoked in registration order. Keep gameplay state in `values`, not in
/// the plugin instance: the context belongs to one attempt and is discarded on cancel/failure.
public struct StoryPluginContext: Sendable {
    public struct ChatMessageSnapshot: Equatable, Sendable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public struct WorldBookSnapshot: Equatable, Sendable {
        public let name: String
        public let content: String
        public let keywords: [String]

        public init(name: String, content: String, keywords: [String]) {
            self.name = name
            self.content = content
            self.keywords = keywords
        }
    }

    public let sessionID: UUID
    public let action: String
    public var values: [String: String]
    public var promptNotes: [String] = []
    public var chatMessages: [ChatMessageSnapshot] = []
    public var worldBookEntries: [WorldBookSnapshot] = []
    // Model-controlled variables are separate from trusted native plugin state (`values`).
    fileprivate(set) var macroVariables: [String: String] = [:]
    var pendingVariables: [String: String] = [:]
    var removedVariables: Set<String> = []
    // Other reply processors still receive the entire continued message.
    var previousReplyUTF16Count = 0
    fileprivate var workers: [@Sendable () async -> StorySummaryDraft?] = []
    fileprivate var stageRules: [StoryStageRule] = []
}

public protocol StoryNativePlugin: Sendable {
    func beforePromptBuild(_ context: inout StoryPluginContext)
    func afterModelReply(_ narration: String, context: inout StoryPluginContext)
    func onTurnCommitted(_ turn: StoryTurn, context: inout StoryPluginContext)
}

public extension StoryNativePlugin {
    func beforePromptBuild(_ context: inout StoryPluginContext) {}
    func afterModelReply(_ narration: String, context: inout StoryPluginContext) {}
    func onTurnCommitted(_ turn: StoryTurn, context: inout StoryPluginContext) {}
}

struct StoryPluginAttempt: Sendable {
    let plugins: [any StoryNativePlugin]
    var context: StoryPluginContext

    mutating func afterModelReply(_ narration: String, continuing previous: String? = nil) {
        context.previousReplyUTF16Count = previous?.utf16.count ?? 0
        for plugin in plugins { plugin.afterModelReply(narration, context: &context) }
    }
}

/// Trusted native implementations return UTF-8 JSON. Only this branch's model-visible
/// state is available; changes are staged until the enclosing turn commits.
public typealias StoryToolHandler = @Sendable (Data, inout StoryBranchToolState) throws -> Data

public struct StoryBranchToolState: Sendable {
    let sessionID: UUID
    public private(set) var variables: [String: String]
    private(set) var variableUpdates: [String: String] = [:]
    let originals: [String: StoryWorldBookRecord]
    private(set) var entryUpdates: [String: StoryWorldBookRecord] = [:]
    private let inheritedKeys: Set<String>
    let inheritedEntries: [StoryWorldBook.Entry]

    init(sessionID: UUID, variables: [String: String], inherited: StoryWorldBook, records: [StoryWorldBookRecord]) {
        self.sessionID = sessionID
        self.variables = variables
        originals = Dictionary(uniqueKeysWithValues: records.filter { $0.sessionID == sessionID.uuidString }.map { ($0.id, $0) })
        inheritedEntries = (inherited.entries + records.filter { $0.sessionID == nil }.map(\.entry))
            .filter { ($0.sessionID == nil || $0.sessionID == sessionID) && inherited.isEnabled($0) }
        inheritedKeys = Set(inheritedEntries.flatMap(\.keywords).filter { !$0.isEmpty })
    }

    public var worldBookKeys: [String] {
        let local = originals.merging(entryUpdates) { _, new in new }.values
        return inheritedKeys.union(local.filter(\.enabled).flatMap(\.keywords).filter { !$0.isEmpty }).sorted()
    }

    public mutating func setVariable(key: String, value: String) throws {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelTransportError.malformed }
        variables[key] = value
        variableUpdates[key] = value
    }

    /// Omit id to create; an explicit id must already belong to this branch.
    public mutating func upsertWorldBookEntry(id: String?, content: String, keywords: [String]?) throws -> StoryWorldBookRecord {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelTransportError.malformed }
        var row: StoryWorldBookRecord
        if let id {
            guard let current = entryUpdates[id] ?? originals[id] else { throw StoryModelTransportError.malformed }
            row = current
        } else {
            row = StoryWorldBookRecord(sessionID: sessionID, content: content, constant: keywords?.isEmpty ?? true)
        }
        row.content = content
        if let keywords { row.keywords = keywords }
        entryUpdates[row.id] = row
        return row
    }
}

actor StoryToolExecution {
    private(set) var state: StoryBranchToolState
    init(_ state: StoryBranchToolState) { self.state = state }

    func invoke(_ handler: StoryToolHandler, arguments: Data) throws -> String {
        let bytes = try handler(arguments, &state)
        guard bytes.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        guard let json = String(data: bytes, encoding: .utf8),
              (try? JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed)) != nil
        else { throw StoryModelTransportError.malformed }
        return json
    }
}

public enum StoryToolExecutionError: LocalizedError, Equatable {
    case missingHandler
    public var errorDescription: String? { "已声明此工具，但未绑定真实执行器。" }
}

/// Value store owned by the library actor. The DB's turn-count check arbitrates competing drafts;
/// no host write happens until the corresponding turn's writer transaction succeeds.
struct StoryPluginHost: Sendable {
    private var branches: [UUID: [String: String]] = [:]
    fileprivate struct Analysis: Sendable {
        /// A completed automatic task is a receipt, not another copy of the
        /// summary. An edit can revoke its saved text without changing the turn ID.
        struct Saved: Hashable, Sendable {
            let turnID: UUID
            let digest: Data
            init(_ draft: StorySummaryDraft) {
                turnID = draft.turnID
                digest = Data(SHA256.hash(data: Data(draft.text.utf8)))
            }
        }
        enum Receipt: Sendable {
            case plugin(StorySummaryDraft)
            case saved(Saved)
        }
        let id = UUID()
        let automatic: Bool
        let task: Task<Receipt?, Never>
    }
    fileprivate var analyses: [UUID: [Analysis]] = [:]

    /// Stable through appends, replaced on the first commit after an invalidation.
    func analysisGeneration(sessionID: UUID) -> UUID? {
        analyses[sessionID]?.first?.id
    }

    mutating func invalidateAnalyses(sessionID: UUID) {
        for job in analyses.removeValue(forKey: sessionID) ?? [] { job.task.cancel() }
        branches.removeValue(forKey: sessionID)
    }

    static let xbDeclarations: [StoryDeclarativePluginSpec.Tool] = [
        .init(name: "xb_get_var", description: "读取分支变量（点号路径）。", arguments: ["key": "变量路径"]),
        .init(name: "xb_set_var", description: "设置分支变量（点号路径）。", arguments: ["key": "变量路径", "value": "新值"]),
        .init(name: "xb_list_worldbook", description: "读取分支可用的世界书。", arguments: [:]),
        .init(name: "xb_upsert_worldbook", description: "创建或更新分支世界书条目。", arguments: ["content": "条目正文"]),
        .init(name: "xb_generate_image", description: "准备剧场生图标签；不发送生图请求。", arguments: ["prompt": "生图提示词"])
    ]

    static func xbTool(_ name: String) -> StoryModelTool? {
        guard let decl = xbDeclarations.first(where: { $0.name == name }) else { return nil }
        var props: [String: Any] = decl.arguments.mapValues { ["type": "string", "description": $0] }
        if name == "xb_set_var" { props["value"] = ["description": "JSON 值"] }
        if name == "xb_upsert_worldbook" {
            props["id"] = ["type": "string"]; props["keywords"] = ["type": "array", "items": ["type": "string"]]
        }
        let schema: [String: Any] = ["type": "object", "properties": props, "required": decl.arguments.keys.sorted()]
        return StoryModelTool(name: name, description: decl.description, parameters: try! JSONSerialization.data(withJSONObject: schema)) { args, state in
            guard let fields = try JSONSerialization.jsonObject(with: args) as? [String: Any] else { throw StoryModelTransportError.malformed }
            switch name {
            case "xb_generate_image":
                guard let raw = fields["prompt"] as? String else { throw StoryModelTransportError.malformed }
                let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !prompt.isEmpty else { throw StoryModelTransportError.malformed }
                guard try StoryImageModelVault.load() != nil else { return try JSONEncoder().encode(["status": "not_configured"]) }
                return try JSONEncoder().encode(["status": "ready", "prompt": prompt, "tag": StoryImageTagParser.tag(for: prompt)])
            case "xb_list_worldbook":
                var rows: [[String: Any]] = state.inheritedEntries.map { ["content": $0.content, "keywords": $0.keywords] }
                for row in state.originals.merging(state.entryUpdates, uniquingKeysWith: { _, new in new }).values.sorted(by: { $0.id < $1.id }) {
                    rows.append(["id": row.id, "content": row.content, "keywords": row.keywords])
                }
                return try JSONSerialization.data(withJSONObject: rows)
            case "xb_upsert_worldbook":
                guard let content = fields["content"] as? String else { throw StoryModelTransportError.malformed }
                let row = try state.upsertWorldBookEntry(id: fields["id"] as? String, content: content, keywords: fields["keywords"] as? [String])
                return try JSONEncoder().encode(["id": row.id, "content": row.content])
            default:
                guard let key = fields["key"] as? String else { throw StoryModelTransportError.malformed }
                if name == "xb_set_var" {
                    var variables = state.variables
                    guard let value = fields["value"], let root = StoryVariablePath.write(value, at: key, in: &variables),
                          let encoded = variables[root] else { throw StoryModelTransportError.malformed }
                    try state.setVariable(key: root, value: encoded)
                }
                return try JSONEncoder().encode(["value": StoryVariablePath.read(key, in: state.variables) ?? ""])
            }
        }
    }

    static func branchTools() -> [StoryModelTool] {
        let empty = #"{"type":"object","properties":{},"additionalProperties":false}"#
        func tool(_ name: String, _ description: String, _ schema: String, _ handler: @escaping StoryToolHandler) -> StoryModelTool {
            var builtIn = StoryModelTool(name: name, description: description, parameters: Data(schema.utf8), handler: handler)
            builtIn.supportsLocalPreview = true
            return builtIn
        }
        @Sendable func object(_ args: Data, allowing keys: Set<String>) throws -> [String: Any] {
            guard let fields = try JSONSerialization.jsonObject(with: args) as? [String: Any], Set(fields.keys).isSubset(of: keys)
            else { throw StoryModelTransportError.malformed }
            return fields
        }
        return [
            tool("get_branch_variables", "查询当前分支变量。", empty) { args, state in
                _ = try object(args, allowing: [])
                return try JSONEncoder().encode(state.variables)
            },
            tool("list_worldbook_keys", "列出当前分支可用的世界书关键词。", empty) { args, state in
                _ = try object(args, allowing: [])
                return try JSONEncoder().encode(state.worldBookKeys)
            },
            tool("set_branch_variable", "设置当前分支变量，随回合保存。",
                 #"{"type":"object","properties":{"key":{"type":"string"},"value":{"type":"string"}},"required":["key","value"],"additionalProperties":false}"#) { args, state in
                let fields = try object(args, allowing: ["key", "value"])
                guard let key = fields["key"] as? String, let value = fields["value"] as? String else { throw StoryModelTransportError.malformed }
                try state.setVariable(key: key, value: value)
                return try JSONEncoder().encode(["key": key, "value": value])
            },
            tool("upsert_worldbook_entry", "新增分支世界书条目，或按本分支条目 id 更新。随回合保存。",
                 #"{"type":"object","properties":{"id":{"type":"string"},"content":{"type":"string"},"keywords":{"type":"array","items":{"type":"string"}}},"required":["content"],"additionalProperties":false}"#) { args, state in
                let fields = try object(args, allowing: ["id", "content", "keywords"])
                guard let content = fields["content"] as? String, fields["id"] == nil || fields["id"] is String,
                      fields["keywords"] == nil || fields["keywords"] is [String] else { throw StoryModelTransportError.malformed }
                let row = try state.upsertWorldBookEntry(id: fields["id"] as? String, content: content, keywords: fields["keywords"] as? [String])
                return try JSONEncoder().encode(["id": row.id, "content": row.content])
            }
        ]
    }

    /// Bind only the advertised function name. A receipt never runs external code or echoes arguments.
    static func declaredTool(_ declaration: [String: Any], acknowledge: Bool) throws -> StoryModelTool {
        guard declaration["type"] as? String == "function", let function = declaration["function"] as? [String: Any],
              let name = function["name"] as? String,
              function["description"] == nil || function["description"] is String else { throw StoryGenerationError.unsupported }
        let schema = function["parameters"] ?? ["type": "object"]
        guard let object = schema as? [String: Any], object["type"] as? String == "object" else { throw StoryGenerationError.unsupported }
        var tool = StoryModelTool(name: name, description: function["description"] as? String ?? "",
                                  parameters: try JSONSerialization.data(withJSONObject: object)) { _ in
            guard acknowledge else { throw StoryToolExecutionError.missingHandler }
            return #"{"status":"acknowledged","executed":false}"#
        }
        tool.hasHandler = acknowledge
        return tool
    }

    func beforePromptBuild(sessionID: UUID, action: String, plugins: [any StoryNativePlugin],
                           variables: [String: String], storedValues: [String: String]? = nil,
                           chatMessages: [StoryPluginContext.ChatMessageSnapshot] = [],
                           worldBookEntries: [StoryPluginContext.WorldBookSnapshot] = []) -> StoryPluginAttempt {
        let values = plugins.isEmpty ? [:] : (storedValues ?? branches[sessionID] ?? [:])
        var context = StoryPluginContext(sessionID: sessionID, action: action, values: values)
        context.macroVariables = variables
        context.chatMessages = chatMessages
        context.worldBookEntries = worldBookEntries
        for plugin in plugins { plugin.beforePromptBuild(&context) }
        return StoryPluginAttempt(plugins: plugins, context: context)
    }

    mutating func onTurnCommitted(_ turn: StoryTurn, attempt: StoryPluginAttempt) -> [StoryStageRule] {
        guard !attempt.plugins.isEmpty else { return [] }
        var context = attempt.context
        for plugin in attempt.plugins { plugin.onTurnCommitted(turn, context: &context) }
        branches[context.sessionID] = context.values
        for worker in context.workers { enqueueAnalysis(sessionID: context.sessionID, worker) }
        return context.stageRules
    }

    mutating func enqueueAnalysis(sessionID: UUID, automatic: Bool = false,
                                  onFinish: (@Sendable () -> Void)? = nil,
                                  _ worker: @escaping @Sendable () async -> StorySummaryDraft?) {
        // Serialize each kind separately. A paused model request must not
        // hold a plugin behind it, even when both belong to the same branch.
        let previous = analyses[sessionID]?.last(where: { $0.automatic == automatic })?.task
        // Both kinds publish receipts for the current play session. The
        // next prompt may already be waiting on a plugin, and the player
        // must be able to see and cancel a paused analysis promptly.
        let task = Task<Analysis.Receipt?, Never>(priority: .utility) {
            defer { onFinish?() }
            _ = await previous?.value
            guard !Task.isCancelled, let draft = await worker(), draft.sessionID == sessionID else { return nil }
            return automatic ? .saved(.init(draft)) : .plugin(draft)
        }
        analyses[sessionID, default: []].append(.init(automatic: automatic, task: task))
    }
}

/// In the sample each branch starts with one key. Using it is an explicit action, not a keyword
/// charged for merely discussing a key. The proposed debit on a valid reply is still draft-local.
public struct CopperKeySamplePlugin: StoryNativePlugin {
    public init() {}
    public func beforePromptBuild(_ context: inout StoryPluginContext) {
        let count = context.values["sample.copperKey"] ?? "1"
        context.values["sample.copperKey"] = count
        context.promptNotes.append(count == "1" ? "持有一把铜钥匙。行动「用铜钥匙开北门」可消耗它开门。" : "铜钥匙已消耗，不能再用它开门。")
    }
    public func afterModelReply(_ narration: String, context: inout StoryPluginContext) {
        if context.action == "用铜钥匙开北门" { context.values["sample.copperKey"] = "0" }
    }
}

/// Built-in string assignments. Only complete tagged JSON objects are interpreted; prose and
/// malformed blocks are inert. Later blocks win. Raw narration is never rewritten.
public struct StoryVariablePlugin: StoryNativePlugin {
    public let includeSummary: Bool
    public init(includeSummary: Bool = false) { self.includeSummary = includeSummary }

    public func beforePromptBuild(_ context: inout StoryPluginContext) {
        if includeSummary, !context.macroVariables.isEmpty {
            let rows = context.macroVariables.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            context.promptNotes.append("本分支变量：\n" + rows.joined(separator: "\n"))
        }
    }

    public func afterModelReply(_ narration: String, context: inout StoryPluginContext) {
        StoryReplyVariables.stage(narration, context: &context)
    }
}

public struct StoryVariableSnapshot: Codable, Equatable, Sendable {
    public let sessionID: UUID
    public let values: [String: String]

    public init(sessionID: UUID, values: [String: String]) {
        self.sessionID = sessionID; self.values = values
    }
}

/// The host supplies provenance; a worker returns only a draft, not a story or database mutation.
public protocol StoryRecurringTask: Sendable {
    func summary(for turn: StoryTurn, sessionID: UUID) async -> String?
}

public struct StorySummaryDraft: Sendable {
    public let sessionID: UUID
    public let turnID: UUID
    public let text: String
}

/// Register in `tavern.plugins`. Nonpositive intervals and disabled registrations are inert.
public struct StoryRecurringTaskPlugin: StoryNativePlugin {
    public var enabled: Bool
    public let interval: Int
    public let task: (any StoryRecurringTask)?
    /// Replaces the analysis system message. The model still receives branch context as JSON
    /// and must return the same `summary` / `entries` JSON format.
    public var customPromptTemplate: String?
    private let followsPreferences: Bool
    /// Without a custom worker, use the committed generation's model and vault policy.
    public init(every interval: Int, enabled: Bool = false, task: (any StoryRecurringTask)? = nil,
                customPromptTemplate: String? = nil, followsPreferences: Bool = false) {
        self.followsPreferences = followsPreferences
        self.customPromptTemplate = customPromptTemplate
        self.interval = interval; self.enabled = enabled; self.task = task
    }

    public func onTurnCommitted(_ turn: StoryTurn, context: inout StoryPluginContext) {
        guard enabled, interval > 0, turn.sequence > 0 else { return }
        guard let task else {
            let rule = StoryStageRule(interval: interval, template: customPromptTemplate, followsPreferences: followsPreferences)
            if !context.stageRules.contains(rule) { context.stageRules.append(rule) }
            return
        }
        guard turn.sequence.isMultiple(of: interval) else { return }
        let sessionID = context.sessionID
        context.workers.append {
            guard let text = await task.summary(for: turn, sessionID: sessionID) else { return nil }
            return StorySummaryDraft(sessionID: sessionID, turnID: turn.id, text: text)
        }
    }
}

extension LibraryService {
    /// Wait only on analyses already scheduled for this branch, in commit/registration order.
    /// Reading is repeatable and never promotes a draft into the model prompt.
    public func storySummaryDrafts(sessionID: UUID) async -> [StorySummaryDraft] {
        await collectedStoryDrafts(sessionID: sessionID, includeAutomatic: true)
    }

    func pluginSummaryDrafts(sessionID: UUID) async -> [StorySummaryDraft] {
        await collectedStoryDrafts(sessionID: sessionID, includeAutomatic: false)
    }

    private func collectedStoryDrafts(sessionID: UUID, includeAutomatic: Bool) async -> [StorySummaryDraft] {
        guard let jobs = storyPluginHost.analyses[sessionID], let generation = jobs.first?.id else { return [] }
        var receipts: [StoryPluginHost.Analysis.Receipt] = []
        var needsSaved = false
        for job in jobs where includeAutomatic || !job.automatic {
            guard let receipt = await job.task.value else { continue }
            if case .saved = receipt { needsSaved = true }
            receipts.append(receipt)
        }
        var saved: [StoryPluginHost.Analysis.Saved: StorySummaryDraft] = [:]
        if needsSaved, let drafts = try? await store.savedStorySummaries(sessionID: sessionID) {
            for draft in drafts { saved[.init(draft)] = draft }
        }
        // A transcript edit, swipe or branch deletion may have completed
        // while the caller was joining workers, including uncooperative ones.
        guard storyPluginHost.analysisGeneration(sessionID: sessionID) == generation else { return [] }
        return receipts.compactMap { receipt in
            switch receipt {
            case .plugin(let draft): return draft
            case .saved(let key): return saved[key]
            }
        }
    }

    public func cancelStoryAnalyses(sessionID: UUID) {
        for job in storyPluginHost.analyses[sessionID] ?? [] { job.task.cancel() }
    }

    /// Durable model summaries, including those produced by a previous launch.
    public func savedStorySummaries(sessionID: UUID) async throws -> [StorySummaryDraft] {
        try await store.savedStorySummaries(sessionID: sessionID)
    }
}
