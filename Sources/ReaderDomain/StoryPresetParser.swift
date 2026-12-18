import CoreFoundation
import CryptoKit
import Foundation

public struct StoryPresetSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let canSelect: Bool

    public init(id: String, name: String, canSelect: Bool) {
        self.id = id
        self.name = name
        self.canSelect = canSelect
    }
}

public struct StoryPresetTaskMessage: Codable, Hashable, Sendable, Identifiable {
    public var role: String, text: String
    public var id: Self { self }

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public struct StoryPresetTaskArchiveRule: Codable, Hashable, Sendable, Identifiable {
    public var enabled: Bool, position: String, role: String
    public var order: Int, depth: Int, probability: Int
    public var id: Self { self }

    public init(enabled: Bool, position: String, role: String, order: Int, depth: Int, probability: Int) {
        self.enabled = enabled
        self.position = position
        self.role = role
        self.order = order
        self.depth = depth
        self.probability = probability
    }
}

public struct StoryPresetScheduledTask: Codable, Equatable, Sendable, Identifiable {
    public static let defaultExtractRegex = #"/\[([^\s\[\]\/]+)(?:\s[^\[\]]*?)?\]([\s\S]*?)\[\/\1\]/g"#
    public var id: String, name: String, commands: String
    public var interval: Int, floorType: String, triggerTiming: String
    public var disabled: Bool, buttonActivated: Bool, autoEnabled: Bool
    public var extractRegex: String, scaffold: [StoryPresetTaskMessage]
    public var specialIndex: Int?, specialRoleType: String?, historyDepth: Int?, includeWorldInfo: Bool
    public var userPrefEnabled: Bool, userPrefRole: String, userPrefBefore: String, userPrefAfter: String
    public var userPrefInsertAt: Int?, userPrefText: String
    public var cleanAnchors: [String], cleanBlockTags: [String], cleanStripComments: Bool
    public var archiveCallEnabled: Bool, archiveAutoSync: Bool, archiveEntries: [String: StoryPresetTaskArchiveRule]
    public var assignedProfileID: UUID? = nil
    public var helperScriptJSON: String?
    public var taskExtensionJSON: String?
    public var presetStart = false
    public var requiresModelBinding = false
    public var automaticModelCallsAllowed = true

    public init(
        id: String, name: String, commands: String, interval: Int, floorType: String, triggerTiming: String,
        disabled: Bool, buttonActivated: Bool, autoEnabled: Bool, extractRegex: String,
        scaffold: [StoryPresetTaskMessage], specialIndex: Int? = nil, specialRoleType: String? = nil,
        historyDepth: Int? = nil, includeWorldInfo: Bool = false, userPrefEnabled: Bool = false,
        userPrefRole: String = "user", userPrefBefore: String = "", userPrefAfter: String = "",
        userPrefInsertAt: Int? = nil, userPrefText: String = "", cleanAnchors: [String] = [],
        cleanBlockTags: [String] = [], cleanStripComments: Bool = false,
        archiveCallEnabled: Bool = false, archiveAutoSync: Bool = false,
        archiveEntries: [String: StoryPresetTaskArchiveRule] = [:], assignedProfileID: UUID? = nil
    ) {
        self.id = id; self.name = name; self.commands = commands; self.interval = interval
        self.floorType = floorType; self.triggerTiming = triggerTiming; self.disabled = disabled
        self.buttonActivated = buttonActivated; self.autoEnabled = autoEnabled; self.extractRegex = extractRegex
        self.scaffold = scaffold; self.specialIndex = specialIndex; self.specialRoleType = specialRoleType
        self.historyDepth = historyDepth; self.includeWorldInfo = includeWorldInfo
        self.userPrefEnabled = userPrefEnabled; self.userPrefRole = userPrefRole
        self.userPrefBefore = userPrefBefore; self.userPrefAfter = userPrefAfter
        self.userPrefInsertAt = userPrefInsertAt; self.userPrefText = userPrefText
        self.cleanAnchors = cleanAnchors; self.cleanBlockTags = cleanBlockTags
        self.cleanStripComments = cleanStripComments; self.archiveCallEnabled = archiveCallEnabled
        self.archiveAutoSync = archiveAutoSync; self.archiveEntries = archiveEntries
        self.assignedProfileID = assignedProfileID
    }
}

extension StoryPresetScheduledTask {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        commands = try fields.decode(String.self, forKey: .commands)
        interval = try fields.decode(Int.self, forKey: .interval)
        floorType = try fields.decode(String.self, forKey: .floorType)
        triggerTiming = try fields.decode(String.self, forKey: .triggerTiming)
        disabled = try fields.decode(Bool.self, forKey: .disabled)
        buttonActivated = try fields.decode(Bool.self, forKey: .buttonActivated)
        autoEnabled = try fields.decode(Bool.self, forKey: .autoEnabled)
        extractRegex = try fields.decode(String.self, forKey: .extractRegex)
        scaffold = try fields.decode([StoryPresetTaskMessage].self, forKey: .scaffold)
        specialIndex = try fields.decodeIfPresent(Int.self, forKey: .specialIndex)
        specialRoleType = try fields.decodeIfPresent(String.self, forKey: .specialRoleType)
        historyDepth = try fields.decodeIfPresent(Int.self, forKey: .historyDepth)
        includeWorldInfo = try fields.decode(Bool.self, forKey: .includeWorldInfo)
        userPrefEnabled = try fields.decode(Bool.self, forKey: .userPrefEnabled)
        userPrefRole = try fields.decode(String.self, forKey: .userPrefRole)
        userPrefBefore = try fields.decode(String.self, forKey: .userPrefBefore)
        userPrefAfter = try fields.decode(String.self, forKey: .userPrefAfter)
        userPrefInsertAt = try fields.decodeIfPresent(Int.self, forKey: .userPrefInsertAt)
        userPrefText = try fields.decode(String.self, forKey: .userPrefText)
        cleanAnchors = try fields.decode([String].self, forKey: .cleanAnchors)
        cleanBlockTags = try fields.decode([String].self, forKey: .cleanBlockTags)
        cleanStripComments = try fields.decode(Bool.self, forKey: .cleanStripComments)
        archiveCallEnabled = try fields.decode(Bool.self, forKey: .archiveCallEnabled)
        archiveAutoSync = try fields.decode(Bool.self, forKey: .archiveAutoSync)
        archiveEntries = try fields.decode([String: StoryPresetTaskArchiveRule].self, forKey: .archiveEntries)
        assignedProfileID = try fields.decodeIfPresent(UUID.self, forKey: .assignedProfileID)
        helperScriptJSON = try fields.decodeIfPresent(String.self, forKey: .helperScriptJSON)
        taskExtensionJSON = try fields.decodeIfPresent(String.self, forKey: .taskExtensionJSON)
        presetStart = try fields.decodeIfPresent(Bool.self, forKey: .presetStart) ?? false
        requiresModelBinding = try fields.decodeIfPresent(Bool.self, forKey: .requiresModelBinding) ?? false
        automaticModelCallsAllowed = try fields.decodeIfPresent(Bool.self, forKey: .automaticModelCallsAllowed) ?? true
    }
}

public enum StoryCustomTaskScope: Hashable, Codable, Sendable {
    case global
    case character(UUID)

    fileprivate var defaultsKey: String {
        switch self {
        case .global: "StoryCustomScheduledTasks.global"
        case .character(let id): "StoryCustomScheduledTasks.character.\(id.uuidString)"
        }
    }
}

public enum StoryCustomScheduledTaskStore {
    private static let lock = NSLock()
    public static let masterEnabledKey = "story.xiaobaix.scheduledTasks.enabled"

    public static func isMasterEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: masterEnabledKey) == nil || defaults.bool(forKey: masterEnabledKey)
    }

    public static func setMasterEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: masterEnabledKey)
    }

    private static func read(_ scope: StoryCustomTaskScope, _ defaults: UserDefaults) -> [StoryPresetScheduledTask] {
        guard let data = defaults.data(forKey: scope.defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([StoryPresetScheduledTask].self, from: data)) ?? []
    }

    private static func write(_ tasks: [StoryPresetScheduledTask], _ scope: StoryCustomTaskScope, _ defaults: UserDefaults) {
        if tasks.isEmpty { defaults.removeObject(forKey: scope.defaultsKey) }
        else if let data = try? JSONEncoder().encode(tasks) { defaults.set(data, forKey: scope.defaultsKey) }
    }

    public static func load(scope: StoryCustomTaskScope, defaults: UserDefaults = .standard) -> [StoryPresetScheduledTask] {
        lock.withLock { read(scope, defaults) }
    }

    public static func save(_ tasks: [StoryPresetScheduledTask], scope: StoryCustomTaskScope, defaults: UserDefaults = .standard) {
        lock.withLock { write(tasks, scope, defaults) }
    }

    @discardableResult public static func upsert(_ task: StoryPresetScheduledTask, scope: StoryCustomTaskScope,
                                                 defaults: UserDefaults = .standard) -> [StoryPresetScheduledTask] {
        lock.withLock {
            var tasks = read(scope, defaults)
            if let i = tasks.firstIndex(where: { $0.id == task.id }) { tasks[i] = task }
            else { tasks.append(task) }
            write(tasks, scope, defaults)
            return tasks
        }
    }

    @discardableResult public static func delete(id: String, scope: StoryCustomTaskScope,
                                                 defaults: UserDefaults = .standard) -> [StoryPresetScheduledTask] {
        lock.withLock {
            let tasks = read(scope, defaults).filter { $0.id != id }
            write(tasks, scope, defaults)
            return tasks
        }
    }

    public static func cloneCharacterTasks(from source: UUID, to destination: UUID, defaults: UserDefaults = .standard) {
        lock.withLock { write(read(.character(source), defaults), .character(destination), defaults) }
    }

    public static func importTaskJSON(_ data: Data) throws -> [StoryPresetScheduledTask] {
        try StoryPresetParser.importScheduledTasks(data)
    }

    public static func exportTaskJSON(_ task: StoryPresetScheduledTask) throws -> Data {
        var tpl: [String: Any] = ["scaffold": task.scaffold.map { ["role": $0.role, "text": $0.text] },
                                  "includeWorldInfo": task.includeWorldInfo]
        tpl["specialIndex"] = task.specialIndex
        tpl["specialRoleType"] = task.specialRoleType
        tpl["historyDepth"] = task.historyDepth
        var pref: [String: Any] = ["enabled": task.userPrefEnabled, "role": task.userPrefRole, "before": task.userPrefBefore,
                                   "after": task.userPrefAfter, "text": task.userPrefText]
        pref["insertAt"] = task.userPrefInsertAt
        let entries = task.archiveEntries.mapValues { rule -> [String: Any] in
            ["enabled": rule.enabled, "position": rule.position, "role": rule.role,
             "order": rule.order, "depth": rule.depth, "probability": rule.probability]
        }
        let box: [String: Any] = ["tpl": tpl, "userPref": pref, "autoEnabled": task.autoEnabled, "extractRegex": task.extractRegex,
                                  "clean": ["anchors": task.cleanAnchors, "blockTags": task.cleanBlockTags, "stripComments": task.cleanStripComments] as [String: Any],
                                  "archiveCall": ["enabled": task.archiveCallEnabled, "autoSync": task.archiveAutoSync, "entries": entries] as [String: Any]]
        var ext = task.taskExtensionJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        var merged = (ext["LittleWhiteBox"] as? [String: Any] ?? [:]).merging(box) { _, new in new }
        if task.requiresModelBinding { merged["api"] = [String: Any]() }
        ext["LittleWhiteBox"] = merged
        if task.presetStart || ext["presetStart"] != nil { ext["presetStart"] = task.presetStart }
        var row: [String: Any] = ["id": task.id, "name": task.name, "commands": task.commands, "interval": task.interval,
                                  "floorType": task.floorType, "triggerTiming": task.triggerTiming, "disabled": task.disabled,
                                  "buttonActivated": task.buttonActivated, "x": ext]
        if !task.requiresModelBinding { row["assignedProfileID"] = task.assignedProfileID?.uuidString }
        if let helper = task.helperScriptJSON, var reader = try? StoryPresetJSONReader(Data(helper.utf8)),
           let original = try? reader.read().withoutConnectionSettings(forHost: true).encodedData() {
            row["tavern_helper"] = try JSONSerialization.jsonObject(with: original) as? [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys])
    }
}

public struct StoryPresetChatFormat: Codable, Equatable, Sendable {
    public var assistantPrefill: String?, continueNudge: String?, squashSystem: Bool?
    public var sendIfEmpty: String?
    public var newChatPrompt: String?, namesBehavior: Int?, reasoningEffort: String?
    public var newGroupChatPrompt: String?, newExampleChatPrompt: String?, groupNudgePrompt: String?
    public var impersonationPrompt: String?, assistantImpersonation: String?
    public var scenarioFormat: String?, personalityFormat: String?, wiFormat: String?
    public var continuePrefill: Bool?, continuePostfix: String?
    public var maxContext: Int?
    public var customIncludeBodyJSON: String?, customExcludeBodyKeys: [String]?
    public struct Squash: Codable, Equatable, Sendable {
        public let separator: String, prefix: String, suffix: String
    }
    public var chatSquash: Squash?
    public var promptPostProcessing: StoryPromptPostProcessing?
    public var forcedPromptPostProcessing: StoryPromptPostProcessing?

    public init(
        assistantPrefill: String? = nil,
        continueNudge: String? = nil,
        squashSystem: Bool? = nil,
        sendIfEmpty: String? = nil,
        newChatPrompt: String? = nil,
        namesBehavior: Int? = nil,
        reasoningEffort: String? = nil,
        maxContext: Int? = nil,
        customIncludeBodyJSON: String? = nil,
        customExcludeBodyKeys: [String]? = nil,
        chatSquash: Squash? = nil,
        promptPostProcessing: StoryPromptPostProcessing? = nil,
        forcedPromptPostProcessing: StoryPromptPostProcessing? = nil
    ) {
        self.assistantPrefill = assistantPrefill
        self.continueNudge = continueNudge
        self.squashSystem = squashSystem
        self.sendIfEmpty = sendIfEmpty
        self.newChatPrompt = newChatPrompt
        self.namesBehavior = namesBehavior
        self.reasoningEffort = reasoningEffort
        self.maxContext = maxContext
        self.customIncludeBodyJSON = customIncludeBodyJSON
        self.customExcludeBodyKeys = customExcludeBodyKeys
        self.chatSquash = chatSquash
        self.promptPostProcessing = promptPostProcessing
        self.forcedPromptPostProcessing = forcedPromptPostProcessing
    }
}

/// The complete LogUpload object is discarded. Only these two observations can
/// survive into the local inspector, never into a host, request or ST export.
public struct StoryPresetLogUploadNotice: Codable, Equatable, Sendable {
    public let enabled: Bool?
    public let hasAddress: Bool

    init(_ declaration: StoryPresetJSON) {
        let values = declaration.object
        enabled = values?["enabled"]?.bool
        guard let text = values?["url"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace),
              let address = URLComponents(string: text),
              let scheme = address.scheme?.lowercased(), ["https", "http"].contains(scheme),
              address.host?.isEmpty == false else {
            hasAddress = false
            return
        }
        hasAddress = true
    }
}

public struct StoryPresetVersion: Codable, Equatable, Sendable {
    public internal(set) var summary: StoryPresetSummary
    public var entries: [StoryPresetEntry]
    public internal(set) var issues: [String]
    public let parameters: [String: String]
    public let ignoredFields: [String]
    public internal(set) var regexRules: [StoryRegexRule]
    public internal(set) var regexConflictCount = 0
    public internal(set) var prefersBoundRegex = false
    /// Local consent belongs to this imported version. Defaults to allowed unless explicitly disabled (`false`).
    public internal(set) var presetRegexAuthorization: Bool?
    public var activePresetRegexRules: [StoryRegexRule] { presetRegexAuthorization != false ? regexRules : [] }

    public func authorizingPresetRegex(_ allowed: Bool) -> Self {
        var copy = self
        copy.presetRegexAuthorization = allowed
        return copy
    }

    func applyingInitialRegexChoice(_ allowed: Bool?) -> Self {
        guard let allowed, presetRegexAuthorization == nil, !regexRules.isEmpty else { return self }
        return authorizingPresetRegex(allowed)
    }

    public var scheduledTasks: [StoryPresetScheduledTask] = []
    public var chatFormat: StoryPresetChatFormat?
    /// Only the scrubbed extension subtrees are exposed to the plugin bridge.
    public var helperVariablesJSON: String?
    public var toolBindingsJSON: String?
    public var spresetJSON: String?
    /// Only prompt-linked settings, split by namespace and field so a switch edit
    /// doesn't reparse a whole pack or replace opaque fields in the archive.
    var promptExtensionFields: [String: [String: StoryPresetPromptField]]?
    public internal(set) var logUploadNotice: StoryPresetLogUploadNotice?
    /// Never included in the model payload or a JavaScript snapshot.
    var sourceDocument: Data?
    public internal(set) var removedConnectionSettings = false
    public internal(set) var orderGroups: [StoryPresetOrderGroup] = []
    public internal(set) var selectedOrderIndex: Int?
    public internal(set) var unassignedEntries: [StoryPresetEntry] = []
    // Existing snapshots include settings ignored by the old importer. Only hide a name if
    // this snapshot also carries its typed value; old, not-yet-reimported presets still report it.
    public var effectiveIgnoredFields: [String] {
        ignoredFields.filter { key in
            !(key == "continue_nudge_prompt" && chatFormat?.continueNudge != nil
                || key == "squash_system_messages" && chatFormat?.squashSystem != nil
                || key == "send_if_empty" && chatFormat?.sendIfEmpty != nil
                || key == "new_chat_prompt" && chatFormat?.newChatPrompt != nil
                || key == "names_behavior" && chatFormat?.namesBehavior != nil
                || key == "custom_include_body" && chatFormat?.customIncludeBodyJSON != nil
                || key == "custom_exclude_body" && !(chatFormat?.customExcludeBodyKeys ?? []).isEmpty
                || (key == "custom_prompt_post_processing" || key == "prompt_post_processing") && chatFormat?.promptPostProcessing != nil)
        }
    }
    // On explicit re-import, replace pre-editor projections once; never reset an edited snapshot.
    var snapshotRevision = 6

    public init(
        summary: StoryPresetSummary, entries: [StoryPresetEntry], issues: [String],
        parameters: [String: String], ignoredFields: [String], regexRules: [StoryRegexRule],
        scheduledTasks: [StoryPresetScheduledTask] = []
    ) {
        self.summary = summary; self.entries = entries; self.issues = issues
        self.parameters = parameters; self.ignoredFields = ignoredFields; self.regexRules = regexRules
        self.scheduledTasks = scheduledTasks
    }
}

extension StoryPresetVersion {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(summary: try fields.decode(StoryPresetSummary.self, forKey: .summary),
                  entries: try fields.decode([StoryPresetEntry].self, forKey: .entries),
                  issues: try fields.decode([String].self, forKey: .issues),
                  parameters: try fields.decode([String: String].self, forKey: .parameters),
                  ignoredFields: try fields.decode([String].self, forKey: .ignoredFields),
                  regexRules: try fields.decodeIfPresent([StoryRegexRule].self, forKey: .regexRules) ?? [])
        scheduledTasks = try fields.decodeIfPresent([StoryPresetScheduledTask].self, forKey: .scheduledTasks) ?? []
        regexConflictCount = try fields.decodeIfPresent(Int.self, forKey: .regexConflictCount) ?? 0
        prefersBoundRegex = try fields.decodeIfPresent(Bool.self, forKey: .prefersBoundRegex) ?? false
        presetRegexAuthorization = try fields.decodeIfPresent(Bool.self, forKey: .presetRegexAuthorization)
        promptExtensionFields = try fields.decodeIfPresent([String: [String: StoryPresetPromptField]].self, forKey: .promptExtensionFields)
        chatFormat = try fields.decodeIfPresent(StoryPresetChatFormat.self, forKey: .chatFormat)
        helperVariablesJSON = try fields.decodeIfPresent(String.self, forKey: .helperVariablesJSON)
        toolBindingsJSON = try fields.decodeIfPresent(String.self, forKey: .toolBindingsJSON)
        spresetJSON = try fields.decodeIfPresent(String.self, forKey: .spresetJSON)
        logUploadNotice = try fields.decodeIfPresent(StoryPresetLogUploadNotice.self, forKey: .logUploadNotice)
        sourceDocument = try fields.decodeIfPresent(Data.self, forKey: .sourceDocument)
        removedConnectionSettings = try fields.decodeIfPresent(Bool.self, forKey: .removedConnectionSettings) ?? false
        orderGroups = try fields.decodeIfPresent([StoryPresetOrderGroup].self, forKey: .orderGroups) ?? []
        selectedOrderIndex = try fields.decodeIfPresent(Int.self, forKey: .selectedOrderIndex)
        unassignedEntries = try fields.decodeIfPresent([StoryPresetEntry].self, forKey: .unassignedEntries) ?? []
        snapshotRevision = try fields.decodeIfPresent(Int.self, forKey: .snapshotRevision) ?? 0
    }
}

/// Inspection data, not executable rules: preserve ST pattern syntax and placement restrictions.
public struct StoryRegexRule: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case source, promptHistory, display }
    public let name: String
    public let pattern: String
    public let substituteRegex: Int
    public let trimStrings: [String]
    public let replacement: String
    public let enabled: Bool
    public let stages: [Stage]
    public let placement: [Int]
    // Older snapshots did not distinguish an omitted placement from [].
    // Preserve their defaults until an explicit empty selection is imported.
    let explicitEmptyPlacement: Bool?
    public let minDepth: Int?
    public let maxDepth: Int?
    /// Absent on older partial imports. Never rewrite user edits without an explicit opt-in.
    public let runOnEdit: Bool?
    public let scriptID: String?

    /// Older card snapshots can contain inspection-only fragments with no script
    /// identity. A real edit flag (including false) also identifies an ST script.
    var isScript: Bool {
        runOnEdit != nil || scriptID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public init(
        name: String,
        pattern: String,
        replacement: String,
        trimStrings: [String] = [], substituteRegex: Int = 0,
        enabled: Bool,
        stages: [Stage],
        placement: [Int],
        minDepth: Int? = nil,
        maxDepth: Int? = nil,
        runOnEdit: Bool? = nil,
        scriptID: String? = nil,
        explicitEmptyPlacement: Bool? = nil
    ) {
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.substituteRegex = substituteRegex
        self.trimStrings = trimStrings
        self.enabled = enabled
        self.stages = stages
        self.placement = placement
        self.explicitEmptyPlacement = placement.isEmpty && explicitEmptyPlacement == true ? true : nil
        self.minDepth = minDepth
        self.maxDepth = maxDepth
        self.runOnEdit = runOnEdit
        self.scriptID = scriptID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            pattern: try c.decode(String.self, forKey: .pattern),
            replacement: try c.decode(String.self, forKey: .replacement),
            trimStrings: try c.decodeIfPresent([String].self, forKey: .trimStrings) ?? [],
            substituteRegex: try c.decodeIfPresent(Int.self, forKey: .substituteRegex) ?? 0,
            enabled: try c.decode(Bool.self, forKey: .enabled),
            stages: try c.decode([Stage].self, forKey: .stages),
            placement: try c.decode([Int].self, forKey: .placement),
            minDepth: try c.decodeIfPresent(Int.self, forKey: .minDepth),
            maxDepth: try c.decodeIfPresent(Int.self, forKey: .maxDepth),
            runOnEdit: try c.decodeIfPresent(Bool.self, forKey: .runOnEdit),
            scriptID: try c.decodeIfPresent(String.self, forKey: .scriptID),
            explicitEmptyPlacement: try c.decodeIfPresent(Bool.self, forKey: .explicitEmptyPlacement)
        )
    }
}

// The editor round-trips ordinary entry fields. Give host slots an editable spelling,
// but never reinterpret matching literal text on import or legacy snapshot decode.
enum StoryPresetSlot: String, Sendable {
    case worldInfoBefore, worldInfoAfter, personaDescription, charDescription, charPersonality, scenario, dialogueExamples
    var template: String { "{{\(rawValue)}}" }
}

enum StoryCatGodMarkup {
    static let token = try! NSRegularExpression(pattern: #"(?is)<<<\|catgodml\|(.*?)>>>"#)
    static func menu(_ text: String) -> (String, String, Bool)? {
        guard text.contains("<<<") else { return nil }
        let source = text as NSString
        for m in token.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let fields = source.substring(with: m.range(at: 1)).split(separator: ":", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if fields.count == 3, ["menu", "radio"].contains(fields[0].lowercased()), !fields[1].isEmpty, !fields[2].isEmpty {
                return (fields[1], fields[2], fields[0].lowercased() == "radio")
            }
        }
        return nil
    }
    static func stripped(_ text: String) -> String {
        guard text.contains("<<<") else { return text }
        return token.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
}

public struct StoryPresetEntry: Codable, Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let role: String
    public var enabled: Bool
    public internal(set) var content: String
    public let isHistory: Bool
    public let injectionPosition: Int
    public let injectionDepth: Int
    public let injectionOrder: Int
    public let menuGroup: String?, menuLabel: String?, isRadioMenu: Bool
    public var injectionTriggers: [String] = []
    public let isBuiltinSlot: Bool
    public var forbidOverrides: Bool
    var slot: StoryPresetSlot? { isBuiltinSlot ? StoryPresetSlot(rawValue: identifier) : nil }

    public init(identifier: String, name: String = "", role: String, enabled: Bool, content: String,
                isHistory: Bool, injectionPosition: Int = 0, injectionDepth: Int = 4, injectionOrder: Int = 100,
                isBuiltinSlot: Bool? = nil, injectionTriggers: [String] = [], menuGroup: String? = nil, menuLabel: String? = nil, isRadioMenu: Bool = false, forbidOverrides: Bool = false) {
        self.forbidOverrides = forbidOverrides
        let menu = StoryCatGodMarkup.menu(name) ?? StoryCatGodMarkup.menu(content)
        self.menuGroup = menuGroup ?? menu?.0; self.menuLabel = menuLabel ?? menu?.1
        self.isRadioMenu = isRadioMenu || menu?.2 == true
        self.injectionTriggers = injectionTriggers
        self.isBuiltinSlot = isBuiltinSlot ?? (StoryPresetSlot(rawValue: identifier)?.template == content)
        self.identifier = identifier
        self.name = name
        self.role = role
        self.enabled = enabled
        self.content = content
        self.isHistory = isHistory
        self.injectionPosition = injectionPosition
        self.injectionDepth = injectionDepth
        self.injectionOrder = injectionOrder
    }

    // Snapshots saved before depth injection contained only relative entries.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(identifier: try fields.decode(String.self, forKey: .identifier),
                  name: try fields.decodeIfPresent(String.self, forKey: .name) ?? "",
                  role: try fields.decode(String.self, forKey: .role),
                  enabled: try fields.decode(Bool.self, forKey: .enabled),
                  content: try fields.decode(String.self, forKey: .content),
                  isHistory: try fields.decode(Bool.self, forKey: .isHistory),
                  injectionPosition: try fields.decodeIfPresent(Int.self, forKey: .injectionPosition) ?? 0,
                  injectionDepth: try fields.decodeIfPresent(Int.self, forKey: .injectionDepth) ?? 4,
                  injectionOrder: try fields.decodeIfPresent(Int.self, forKey: .injectionOrder) ?? 100,
                  isBuiltinSlot: try fields.decodeIfPresent(Bool.self, forKey: .isBuiltinSlot) ?? false,
                  injectionTriggers: try fields.decodeIfPresent([String].self, forKey: .injectionTriggers) ?? [],
                  menuGroup: try fields.decodeIfPresent(String.self, forKey: .menuGroup), menuLabel: try fields.decodeIfPresent(String.self, forKey: .menuLabel),
                  isRadioMenu: try fields.decodeIfPresent(Bool.self, forKey: .isRadioMenu) ?? false,
                  forbidOverrides: try fields.decodeIfPresent(Bool.self, forKey: .forbidOverrides) ?? false)
    }
}

/// Only the selected group participates in generation. Plugin discovery spans all groups.
enum StoryPresetParser {
    typealias Object = [String: StoryPresetJSON]
    private static let builtins: Set<String> = [
        "main", "nsfw", "jailbreak", "enhanceDefinitions", "dialogueExamples", "worldInfoBefore",
        "worldInfoAfter", "charDescription", "charPersonality", "personaDescription", "scenario"
    ]
    private static let ignoredKeys: Set<String> = [
        "custom_url", "reverse_proxy", "proxy_password", "api_key", "api_url_scale", "custom_include_headers",
        "name", "show_external_models", "openai_model", "custom_model", "new_chat_prompt", "continue_nudge_prompt",
        "squash_system_messages", "wrap_in_quotes", "send_if_empty", "custom_include_body", "custom_exclude_body",
        "names_behavior", "n", "bias_preset_selected", "chat_completion_source"
    ]

    static func parse(_ data: Data, fallbackName: String, selectedOrderIndex: Int? = nil) throws -> StoryPresetVersion {
        var reader = try StoryPresetJSONReader(data)
        guard let root = try reader.read().object,
              root["spec"]?.string?.hasPrefix("chara_card") != true,
              root["first_mes"] == nil, root["entries"] == nil,
              let groups = root["prompt_order"]?.array else {
            throw StoryPresetParseError.format
        }
        var archive = root
        var uploadNotice: StoryPresetLogUploadNotice?
        let removedUpload = try StoryPresetUploadPrivacy.document(&archive, notice: &uploadNotice)
        guard let prompts = archive["prompts"]?.array else { throw StoryPresetParseError.format }
        // ST identifier lookup is exact; Swift String equality folds canonically equivalent spellings.
        var definitions = [Data: Object]()
        for prompt in prompts {
            guard let obj = prompt.object, let id = identifier(obj),
                  definitions.updateValue(obj, forKey: Data(id.utf8)) == nil else {
                throw StoryPresetParseError.definition
            }
        }
        let selected = try selectedOrderIndex ?? globalOrder(groups)
        guard groups.indices.contains(selected), let rows = groups[selected].object?["order"]?.array else {
            throw StoryPresetParseError.group
        }
        var issues: [String] = [], parameters: [String: String] = [:], ignored: [String] = []
        inspectSettings(root, issues: &issues, parameters: &parameters, ignored: &ignored)
        var entries: [StoryPresetEntry] = [], seen: Set<Data> = []
        for (index, item) in rows.enumerated() {
            guard let row = item.object, let id = identifier(row),
                  let enabled = row["enabled"]?.bool, seen.insert(Data(id.utf8)).inserted else {
                throw StoryPresetParseError.order
            }
            let definition = definitions[Data(id.utf8)]
            let history = id == "chatHistory"
            let text = definition?["content"]?.string ?? ""
            let rawRole = definition?["role"]
            let role = blank(rawRole) ? "system" : (rawRole?.string ?? "")
            let knownRole = ["system", "assistant", "user"].contains(role)
            let slot = definition.flatMap { def in
                blank(def["content"]) && def["marker"]?.bool == true ? StoryPresetSlot(rawValue: id) : nil
            }
            if slot == nil, !history, let definition, isPlaceholder(definition, id: id, enabled: enabled) { continue }
            entries.append(entry(id: id, definition: definition ?? [:], enabled: enabled))
            guard enabled else { continue }
            let location = "所选排序第 \(index + 1) 项："
            guard let definition else {
                issues.append(location + "找不到启用项的定义。")
                continue
            }
            if let position = definition["injection_position"], !isNull(position), position.integer != 0 && position.integer != 1 {
                issues.append(location + "注入位置必须为 0 或 1。")
            }
            if let depth = definition["injection_depth"], !isNull(depth), (depth.integer ?? -1) < 0 {
                issues.append(location + "注入深度必须为非负整数。")
            }
            if let order = definition["injection_order"], !isNull(order), order.integer == nil {
                issues.append(location + "注入顺序必须为整数。")
            }
            if history {
                if definition["marker"]?.bool != true || !emptyHistoryBody(definition["content"]) {
                    issues.append(location + "chatHistory 必须是无正文的历史标记。")
                }
            } else {
                if let marker = definition["marker"], !isNull(marker), marker.bool == nil { issues.append(location + "marker 必须为布尔值。") }
                if !knownRole || (slot == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    issues.append(location + "角色不支持或缺少正文。")
                }
            }
        }
        if !entries.contains(where: { $0.isHistory && $0.enabled }) {
            issues.append("chatHistory 缺失或未启用。")
        }
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = displayName(root["name"]?.string) ?? displayName(fallbackName) ?? "未命名预设"
        let regex = regexProjection(root)
        var result = StoryPresetVersion(summary: .init(id: id, name: name, canSelect: issues.isEmpty), entries: entries,
                     issues: issues, parameters: parameters, ignoredFields: ignored, regexRules: regex.rules,
                     scheduledTasks: scheduledTasks(root, groups: groups))
        result.regexConflictCount = regex.conflicts
        let squash = root["extensions"]?.object?["SPreset"]?.object?["ChatSquash"]?.object
        var format = StoryPresetChatFormat(
            assistantPrefill: root["assistant_prefill"]?.string,
            continueNudge: root["continue_nudge_prompt"]?.string,
            squashSystem: root["squash_system_messages"]?.bool,
            sendIfEmpty: root["send_if_empty"]?.string,
            newChatPrompt: root["new_chat_prompt"]?.string,
            namesBehavior: root["names_behavior"]?.integer,
            reasoningEffort: {
                guard let raw = root["reasoning_effort"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { return nil }
                return raw
            }(),
            maxContext: {
                if let val = root["openai_max_context"]?.integer ?? root["max_context"]?.integer, val > 0 {
                    return val
                }
                return nil
            }(),
            customIncludeBodyJSON: parseCustomIncludeBodyJSON(from: root["custom_include_body"]),
            customExcludeBodyKeys: parseCustomExcludeBodyKeys(from: root["custom_exclude_body"])
        )
        if let squash, squash["enabled"]?.bool == true {
            let separator = squash["enable_squashed_separator"]?.bool == true ? squash["squashed_separator_string"]?.string : nil
            let divider: String = separator ?? squash["separator"]?.string ?? "\n\n"
            let leading: String = squash["prefix_system"]?.string ?? squash["prefix"]?.string ?? ""
            let trailing: String = squash["suffix_system"]?.string ?? squash["suffix"]?.string ?? ""
            format.chatSquash = StoryPresetChatFormat.Squash(separator: divider, prefix: leading, suffix: trailing)
        }
        if let rawPost = root["custom_prompt_post_processing"]?.string ?? root["prompt_post_processing"]?.string,
           let parsedPost = StoryPromptPostProcessing(tavernValue: rawPost) {
            format.promptPostProcessing = parsedPost
        }
        if let forced = root["extensions"]?.object?["SPreset"]?.object?["ForcedPostProcessing"]?.object,
           forced["enabled"]?.bool == true,
           let rawMode = forced["mode"]?.string,
           let parsedForced = StoryPromptPostProcessing(tavernValue: rawMode),
           parsedForced != .none {
            format.forcedPromptPostProcessing = parsedForced
        }
        format.newGroupChatPrompt = root["new_group_chat_prompt"]?.string
        format.newExampleChatPrompt = root["new_example_chat_prompt"]?.string
        format.groupNudgePrompt = root["group_nudge_prompt"]?.string
        format.impersonationPrompt = root["impersonation_prompt"]?.string
        format.assistantImpersonation = root["assistant_impersonation"]?.string
        format.scenarioFormat = root["scenario_format"]?.string
        format.personalityFormat = root["personality_format"]?.string
        format.wiFormat = root["wi_format"]?.string
        format.continuePrefill = root["continue_prefill"]?.bool
        format.continuePostfix = root["continue_postfix"]?.string
        result.chatFormat = format
        let helper = root["extensions"]?.object?["tavern_helper"]?.object
        result.helperVariablesJSON = helper?["variables"]?.hostJSON
        if var sp = root["extensions"]?.object?["SPreset"]?.object {
            result.toolBindingsJSON = sp.removeValue(forKey: "ToolBindings")?.hostJSON
            if let upload = sp.removeValue(forKey: "LogUpload") {
                result.logUploadNotice = StoryPresetLogUploadNotice(upload)
            }
            sp.removeValue(forKey: "RegexBinding")
            result.spresetJSON = StoryPresetJSON.object(sp).hostJSON
        }
        result.orderGroups = groups.enumerated().compactMap { index, value in
            guard let group = value.object, let id = group["character_id"]?.integer,
                  let rows = group["order"]?.array else { return nil }
            return .init(id: index, characterID: id, count: rows.count)
        }
        result.selectedOrderIndex = selected
        result.unassignedEntries = prompts.compactMap { prompt in
            guard let def = prompt.object, let id = identifier(def), !seen.contains(Data(id.utf8)) else { return nil }
            return entry(id: id, definition: def, enabled: false)
        }
        result.logUploadNotice = result.logUploadNotice ?? uploadNotice
        let safe = StoryPresetJSON.object(archive).withoutConnectionSettings()
        result.capturePromptExtensions(from: safe.object ?? [:])
        result.removedConnectionSettings = removedUpload || safe != .object(archive)
        if result.removedConnectionSettings { result.sourceDocument = try safe.encodedData() }
        else { result.sourceDocument = data }
        return result
    }

    static func entry(id: String, definition: [String: StoryPresetJSON], enabled: Bool) -> StoryPresetEntry {
        let history = id == "chatHistory", text = definition["content"]?.string ?? ""
        let role = blank(definition["role"]) ? "system" : (definition["role"]?.string ?? "")
        let slot = blank(definition["content"]) && definition["marker"]?.bool == true ? StoryPresetSlot(rawValue: id) : nil
        return .init(identifier: id, name: definition["name"]?.string ?? "",
                     role: !history && ["system", "assistant", "user"].contains(role) ? role : "",
                     enabled: enabled, content: slot?.template ?? (history ? "" : text), isHistory: history,
                     injectionPosition: definition["injection_position"]?.integer ?? 0,
                     injectionDepth: definition["injection_depth"]?.integer ?? 4,
                     injectionOrder: definition["injection_order"]?.integer ?? 100, isBuiltinSlot: slot != nil,
                     injectionTriggers: definition["injection_trigger"]?.array?.compactMap(\.string) ?? [],
                     forbidOverrides: definition["forbid_overrides"]?.bool ?? false)
    }

    static let disallowedPassthroughBodyKeys: Set<String> = [
        "api_key", "custom_url", "reverse_proxy", "proxy_password", "custom_include_headers",
        "model", "messages", "tools", "stream"
    ]

    static func parseCustomIncludeBodyJSON(from value: StoryPresetJSON?) -> String? {
        guard let value else { return nil }
        var obj: [String: Any]?
        switch value {
        case .object(let map):
            var converted: [String: Any] = [:]
            for (k, v) in map {
                if let anyVal = jsonPrimitive(v) { converted[k] = anyVal }
            }
            obj = converted
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}"),
               let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] {
                obj = parsed
            } else {
                var yamlMap: [String: Any] = [:]
                for line in trimmed.components(separatedBy: .newlines) {
                    let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty, !clean.hasPrefix("#"),
                          let colon = clean.firstIndex(of: ":") else { continue }
                    let key = clean[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
                    let valText = clean[clean.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty, !valText.isEmpty else { continue }
                    if valText == "true" { yamlMap[key] = true }
                    else if valText == "false" { yamlMap[key] = false }
                    else if let intVal = Int(valText) { yamlMap[key] = intVal }
                    else if let dblVal = Double(valText), dblVal.isFinite { yamlMap[key] = dblVal }
                    else if (valText.hasPrefix("{") || valText.hasPrefix("[")),
                            let nested = try? JSONSerialization.jsonObject(with: Data(valText.utf8)) {
                        yamlMap[key] = nested
                    } else {
                        yamlMap[key] = valText.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    }
                }
                if !yamlMap.isEmpty { obj = yamlMap }
            }
        default:
            return nil
        }
        guard var filtered = obj, !filtered.isEmpty else { return nil }
        for blocked in disallowedPassthroughBodyKeys {
            filtered.removeValue(forKey: blocked)
        }
        guard !filtered.isEmpty,
              let encoded = try? JSONSerialization.data(withJSONObject: filtered, options: [.sortedKeys]),
              var reader = try? StoryPresetJSONReader(encoded), let tree = try? reader.read() else { return nil }
        let safe = tree.withoutConnectionSettings(forHost: true)
        guard safe.object?.isEmpty == false, let bytes = try? safe.encodedData() else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func jsonPrimitive(_ value: StoryPresetJSON) -> Any? {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .string(let s): return s
        case .number(let raw):
            if let i = Int(raw) { return i }
            if let d = Double(raw), d.isFinite { return d }
            return nil
        case .array(let arr):
            return arr.compactMap { jsonPrimitive($0) }
        case .object(let obj):
            var out: [String: Any] = [:]
            for (k, v) in obj {
                if let converted = jsonPrimitive(v) { out[k] = converted }
            }
            return out
        }
    }

    private static func parseCustomExcludeBodyKeys(from value: StoryPresetJSON?) -> [String]? {
        guard let value else { return nil }
        let protected: Set<String> = ["model", "messages"]
        let rawKeys: [String]
        switch value {
        case .array(let arr):
            rawKeys = arr.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        case .string(let raw):
            rawKeys = raw.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "\r" })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        default:
            return nil
        }
        let clean = rawKeys.filter { !$0.isEmpty && !protected.contains($0) }
        return clean.isEmpty ? nil : clean
    }

    private static func blank(_ value: StoryPresetJSON?) -> Bool {
        emptyHistoryBody(value) || value?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
    }

    private static func isPlaceholder(_ definition: Object, id: String, enabled: Bool) -> Bool {
        // Known slot identifiers must not silently hide a malformed marker flag.
        if StoryPresetSlot(rawValue: id) != nil, let marker = definition["marker"], !isNull(marker), marker.bool == nil { return false }
        // Other empty markers have no local source. Keep disabled ordinary rows.
        if blank(definition["content"]) { return enabled || definition["marker"]?.bool == true }
        guard enabled else { return false }
        guard !builtins.contains(id), absentOrFalse(definition["system_prompt"]),
              definition["injection_position"] == nil || definition["injection_position"]?.integer == 0 else { return false }
        // Nonempty built-in/system prompts are literal, even if their body looks like a separator.
        guard let body = definition["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let first = body.first, "-=_─━".contains(first), body.count >= 3 else { return false }
        return body.allSatisfy { $0 == first }
    }

    static func scheduledTasks(_ root: Object, groups: [StoryPresetJSON]) -> [StoryPresetScheduledTask] {
        var sources = groups.compactMap { $0.object?["xiaobai_ext"]?.object }
        for key in ["LittleWhiteBox", "xiaobai_ext"] {
            if let source = root["extensions"]?.object?[key]?.object { sources.append(source) }
        }
        var result: [StoryPresetScheduledTask] = [], seen: Set<String> = []
        for source in sources {
            for value in source["scheduledTasks"]?.array ?? [] {
                guard var task = scheduledTask(value), seen.insert(task.id).inserted else { continue }
                task.assignedProfileID = nil
                result.append(task)
            }
        }
        let scripts = root["extensions"]?.object?["tavern_helper"]?.object?["scripts"]?.array ?? []
        for (index, script) in helperScripts(scripts).enumerated() {
            guard let obj = script.object, let content = obj["content"]?.string, !content.isEmpty else { continue }
            let rawID = obj["id"]?.string ?? "", name = obj["name"]?.string ?? ""
            let id = rawID.isEmpty ? "tavern-helper-\(name.isEmpty ? String(index + 1) : name)" : rawID
            guard seen.insert(id).inserted else { continue }
            let enabled = obj["enabled"]?.bool ?? obj["enable"]?.bool ?? true
            let commands = content.contains("<<taskjs>>") ? content : "<<taskjs>>\n" + content + "\n<</taskjs>>"
            var task = StoryPresetScheduledTask(id: id, name: name.isEmpty ? id : name, commands: commands, interval: 1,
                                floorType: "all", triggerTiming: "chat_changed", disabled: !enabled,
                                buttonActivated: obj["button"]?.object?["enabled"]?.bool ?? false, autoEnabled: enabled,
                                extractRegex: StoryPresetScheduledTask.defaultExtractRegex, scaffold: [])
            var metadata = obj.filter { ["id", "name", "type", "button", "data", "enabled"].contains($0.key) }
            metadata["id"] = .string(id)
            metadata["enabled"] = .bool(enabled)
            task.helperScriptJSON = StoryPresetJSON.object(metadata).hostJSON
            result.append(task)
        }
        return result
    }

    /// A disabled folder keeps its scripts available for inspection but cannot start them.
    private static func helperScripts(_ values: [StoryPresetJSON], enabled: Bool = true) -> [StoryPresetJSON] {
        var items = [StoryPresetJSON]()
        for item in values {
            guard var object = item.object else { continue }
            let active = enabled && (object["enabled"]?.bool ?? object["enable"]?.bool ?? true)
            if let children = object["scripts"]?.array ?? object["children"]?.array {
                items += helperScripts(children, enabled: active)
            } else {
                object["enabled"] = .bool(active)
                items.append(.object(object))
            }
        }
        return items
    }

    fileprivate static func importScheduledTasks(_ data: Data) throws -> [StoryPresetScheduledTask] {
        // Standalone task imports accept a single object or a task collection.
        func json(_ value: Any) -> StoryPresetJSON {
            switch value {
            case let object as [String: Any]: return .object(object.mapValues(json))
            case let array as [Any]: return .array(array.map(json))
            case let text as String: return .string(text)
            case let number as NSNumber:
                return CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.stringValue)
            default: return .null
            }
        }
        let root = json(try JSONSerialization.jsonObject(with: data))
        let rows: [StoryPresetJSON]
        if let wrapper = root.object?["scheduledTasks"] {
            guard let array = wrapper.array else { throw StoryPresetParseError.format }
            rows = array
        } else { rows = root.array ?? [root] }
        return try rows.map { row in
            guard let task = scheduledTask(row) else { throw StoryPresetParseError.format }
            return task
        }
    }

    static func scheduledTask(_ value: StoryPresetJSON) -> StoryPresetScheduledTask? {
        guard let row = value.object else { return nil }
        let rawID = row["id"]?.string ?? "", name = row["name"]?.string ?? rawID
        let id = rawID.isEmpty ? name : rawID
        return id.isEmpty ? nil : scheduledTask(row, id: id, name: name.isEmpty ? id : name)
    }

    private static func scheduledTask(_ row: Object, id: String, name: String) -> StoryPresetScheduledTask {
        let box = row["x"]?.object?["LittleWhiteBox"]?.object ?? row["x.LittleWhiteBox"]?.object ?? row["LittleWhiteBox"]?.object ?? [:]
        let tpl = box["tpl"]?.object ?? [:], raw = box["tplRaw"]?.object ?? [:]
        let pref = box["userPref"]?.object ?? [:], clean = box["clean"]?.object ?? [:]
        let archive = box["archiveCall"]?.object ?? [:], disabled = row["disabled"]?.bool == true
        let messages = (tpl["scaffold"]?.array ?? raw["scaffold"]?.array ?? []).compactMap { item -> StoryPresetTaskMessage? in
            guard let message = item.object, let text = message["text"]?.string else { return nil }
            return .init(role: message["role"]?.string ?? "system", text: text)
        }
        let rawRules = archive["entries"]?.object ?? [:]
        var rules: [String: StoryPresetTaskArchiveRule] = [:]
        for (k, item) in rawRules {
            guard let rule = item.object else { continue }
            let rEnabled = rule["enabled"]?.bool ?? true
            let rPos = rule["position"]?.string ?? "beforeHistory"
            let rRole = rule["role"]?.string ?? "system"
            let rOrder = rule["order"]?.integer ?? 100
            let rDepth = rule["depth"]?.integer ?? 4
            let rProb = rule["probability"]?.integer ?? 100
            rules[k] = StoryPresetTaskArchiveRule(enabled: rEnabled, position: rPos, role: rRole, order: rOrder, depth: rDepth, probability: rProb)
        }
        let extractRegex = box["extractRegex"]?.string ?? StoryPresetScheduledTask.defaultExtractRegex
        let specialIndex = tpl["specialIndex"]?.integer ?? raw["specialIndex"]?.integer
        let specialRoleType = tpl["specialRoleType"]?.string ?? raw["specialRoleType"]?.string
        let historyDepth = tpl["historyDepth"]?.integer ?? raw["historyDepth"]?.integer
        let includeWorldInfo = tpl["includeWorldInfo"]?.bool ?? raw["includeWorldInfo"]?.bool ?? false
        let userPrefEnabled = pref["enabled"]?.bool ?? false
        let userPrefRole = pref["role"]?.string ?? "user"
        let userPrefBefore = pref["before"]?.string ?? ""
        let userPrefAfter = pref["after"]?.string ?? ""
        let userPrefInsertAt = pref["insertAt"]?.integer
        let userPrefText = pref["text"]?.string ?? ""
        let cleanAnchors = clean["anchors"]?.array?.compactMap(\.string) ?? []
        let cleanBlockTags = clean["blockTags"]?.array?.compactMap(\.string) ?? []
        let cleanStripComments = clean["stripComments"]?.bool ?? false
        let archiveCallEnabled = archive["enabled"]?.bool ?? false
        let archiveAutoSync = archive["autoSync"]?.bool ?? false
        var task = StoryPresetScheduledTask(id: id, name: name, commands: row["commands"]?.string ?? "", interval: row["interval"]?.integer ?? 0,
                     floorType: row["floorType"]?.string ?? "all", triggerTiming: row["triggerTiming"]?.string ?? "after_ai",
                     disabled: disabled, buttonActivated: row["buttonActivated"]?.bool ?? false,
                     autoEnabled: box["autoEnabled"]?.bool ?? !disabled,
                     extractRegex: extractRegex, scaffold: messages,
                     specialIndex: specialIndex, specialRoleType: specialRoleType,
                     historyDepth: historyDepth, includeWorldInfo: includeWorldInfo,
                     userPrefEnabled: userPrefEnabled, userPrefRole: userPrefRole,
                     userPrefBefore: userPrefBefore, userPrefAfter: userPrefAfter,
                     userPrefInsertAt: userPrefInsertAt, userPrefText: userPrefText,
                     cleanAnchors: cleanAnchors, cleanBlockTags: cleanBlockTags,
                     cleanStripComments: cleanStripComments,
                     archiveCallEnabled: archiveCallEnabled, archiveAutoSync: archiveAutoSync,
                     archiveEntries: rules)
        // An imported endpoint, even a placeholder, cannot opt a user into a different local model.
        task.requiresModelBinding = box["api"] != nil || row["api"] != nil
        task.presetStart = row["x"]?.object?["presetStart"]?.bool ?? false
        if let helper = row["tavern_helper"]?.object {
            let metadata = helper.filter { ["id", "name", "type", "button", "data", "enabled"].contains($0.key) }
            task.helperScriptJSON = StoryPresetJSON.object(metadata).hostJSON
        }
        if row["x"]?.object != nil || !box.isEmpty {
            var ext = row["x"]?.object ?? [:]
            if ext["LittleWhiteBox"] == nil { ext["LittleWhiteBox"] = .object(box) }
            // Only extension-specific additions are stored here. Reconstruct edited settings
            // from their typed fields so a stale imported scaffold cannot override the user.
            if var additions = ext["LittleWhiteBox"]?.object {
                for key in ["tpl", "userPref", "autoEnabled", "extractRegex", "clean", "archiveCall", "api"] {
                    additions.removeValue(forKey: key)
                }
                ext["LittleWhiteBox"] = additions.isEmpty ? nil : .object(additions)
            }
            if !ext.isEmpty { task.taskExtensionJSON = StoryPresetJSON.object(ext).hostJSON }
        }
        if !task.requiresModelBinding {
            task.assignedProfileID = row["assignedProfileID"]?.string.flatMap(UUID.init(uuidString:))
        }
        return task
    }

    static func regexProjection(_ root: Object, preferBound: Bool = false,
                                legacyPlacement: Bool = false) -> (rules: [StoryRegexRule], conflicts: Int) {
        let ext = root["extensions"]?.object
        let base = ext?["regex_scripts"]?.array ?? []
        let bound = ext?["SPreset"]?.object?["RegexBinding"]?.object?["regexes"]?.array ?? []
        func decode(_ item: StoryPresetJSON) -> StoryRegexRule? {
            guard let rule = item.object, let pattern = rule["findRegex"]?.string, !pattern.isEmpty,
                  let replacement = rule["replaceString"]?.string else { return nil }
            for key in ["disabled", "promptOnly", "markdownOnly"] where rule[key] != nil && rule[key]?.bool == nil && rule[key].map(isNull) != true {
                return nil
            }
            var stages: [StoryRegexRule.Stage] = []
            if rule["promptOnly"]?.bool == true { stages.append(.promptHistory) }
            if rule["markdownOnly"]?.bool == true { stages.append(.display) }
            // Neither flag means a source edit in ST, not a display or history filter.
            if stages.isEmpty { stages.append(.source) }
            let targets = rule["placement"]?.array
            let positions: [Int]?
            if legacyPlacement {
                // Reproduce the stored projection for comparison during an upgrade.
                let old = targets?.compactMap(\.integer) ?? []
                positions = old.isEmpty ? nil : old
            } else {
                // Tavern compares numeric targets. Keep 2.0 equivalent to 2 without
                // turning booleans or strings into player-input or reply targets.
                positions = targets?.compactMap { item -> Int? in
                    guard case let .number(raw) = item, let number = Double(raw) else { return nil }
                    return Int(exactly: number)
                }
            }
            let name = displayName(rule["scriptName"]?.string) ?? "未命名规则"
            let trims = rule["trimStrings"]?.array?.compactMap(\.string) ?? []
            let substitution = rule["substituteRegex"]?.integer ?? 0
            return StoryRegexRule(
                name: name, pattern: pattern, replacement: replacement, trimStrings: trims,
                substituteRegex: substitution, enabled: rule["disabled"]?.bool != true,
                stages: stages, placement: positions ?? [],
                minDepth: rule["minDepth"]?.integer, maxDepth: rule["maxDepth"]?.integer,
                runOnEdit: rule["runOnEdit"]?.bool, scriptID: rule["id"]?.string,
                explicitEmptyPlacement: positions?.isEmpty
            )
        }
        // Treat mirrors as references to the same rule, except when their effective
        // settings diverge. Preserve the primary list's order and append unique extras.
        let primary = preferBound ? bound : base
        let secondary = preferBound ? base : bound
        var byID = [Data: StoryRegexRule](), rules = [StoryRegexRule](), conflicts = Set<Data>()
        func identifier(_ item: StoryPresetJSON) -> Data? {
            guard let key = item.object?["id"]?.string, !key.isEmpty else { return nil }
            return Data(key.utf8)
        }
        for item in primary {
            guard let rule = decode(item) else { continue }
            if let id = identifier(item) { byID[id] = rule }
            rules.append(rule)
        }
        for item in secondary {
            guard let rule = decode(item) else { continue }
            if let id = identifier(item), let existing = byID[id] {
                if existing != rule { conflicts.insert(id) }
                continue
            }
            if identifier(item) == nil && primary.contains(item) { continue }
            rules.append(rule)
        }
        return (rules, conflicts.count)
    }

    private static func identifier(_ obj: Object) -> String? {
        guard let id = obj["identifier"]?.string,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    private static func displayName(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func globalOrder(_ groups: [StoryPresetJSON]) throws -> Int {
        let parsed = try groups.enumerated().map { index, group -> (index: Int, id: Int, rows: [StoryPresetJSON]?) in
            guard let obj = group.object, let id = obj["character_id"]?.integer else { throw StoryPresetParseError.group }
            return (index, id, obj["order"]?.array)
        }
        let globals = parsed.filter { $0.id == 100001 }
        if let global = globals.first {
            guard globals.count == 1, global.rows != nil else { throw StoryPresetParseError.group }
            return global.index
        }
        guard !parsed.contains(where: { $0.rows == nil }) else { throw StoryPresetParseError.group }
        let orders = parsed.filter { $0.rows?.isEmpty == false }
        let defaults = orders.filter { group in
            group.id == 100000 && group.rows?.contains {
                $0.object?["identifier"]?.string == "chatHistory" && $0.object?["enabled"]?.bool == true
            } == true
        }
        let candidates = defaults.isEmpty ? orders : defaults
        guard candidates.count == 1 else { throw StoryPresetParseError.fallbackGroup }
        return candidates[0].index
    }

    private static func isNull(_ value: StoryPresetJSON) -> Bool {
        if case .null = value { return true }
        return false
    }

    private static func absentOrFalse(_ value: StoryPresetJSON?) -> Bool {
        guard let value else { return true }
        if case .null = value { return true }
        return value.bool == false
    }

    private static func emptyHistoryBody(_ value: StoryPresetJSON?) -> Bool {
        if case .null? = value { return true }
        return value == nil || value?.string == ""
    }

    private static func inspectSettings(_ root: Object, issues: inout [String], parameters: inout [String: String],
                                        ignored: inout [String]) {
        var hasUnknownFields = false
        for key in root.keys.sorted() where key != "prompts" && key != "prompt_order" {
            guard let value = root[key] else { continue }
            let wireKey = key == "openai_max_tokens" ? "max_tokens" : key
            if key != "max_tokens", StoryPresetSampling.supports(wireKey) {
                if isNull(value) { continue }
                if case let .number(raw) = value, StoryPresetSampling.value(for: wireKey, raw: raw) != nil {
                    parameters[wireKey] = raw
                } else { issues.append("\(key)：参数类型或范围无效。") }
            } else if ["assistant_prefill", "assistant_impersonation", "impersonation_prompt", "scenario_format",
                       "personality_format", "wi_format", "new_group_chat_prompt", "new_example_chat_prompt",
                       "group_nudge_prompt", "continue_prefill", "continue_postfix", "reasoning_effort",
                       "openai_max_context", "max_context"].contains(key) || (key == "squash_system_messages" && value.bool == true) {
                continue
            } else if ignoredKeys.contains(key) {
                ignored.append(key) // Never copy connection, header, or model values.
            } else if key != "extensions" {
                hasUnknownFields = true // Arbitrary field names can themselves contain private data.
            }
        }
        if hasUnknownFields { ignored.append("其他未知字段") }
    }
}

// One numeric allowlist for both import and the request boundary (including decoded snapshots).
enum StoryPresetSampling {
    private static let decimals: [String: ClosedRange<Double>] = [
        "temperature": 0...2, "top_p": 0...1, "presence_penalty": -2...2, "frequency_penalty": -2...2,
        "top_a": 0...1, "min_p": 0...1, "repetition_penalty": 0...Double.greatestFiniteMagnitude
    ]
    private static let integers: [String: ClosedRange<Int>] = [
        "max_tokens": 1...2_147_483_647, "top_k": 0...Int.max, "seed": Int.min...Int.max
    ]
    static func supports(_ key: String) -> Bool { decimals[key] != nil || integers[key] != nil }

    static func value(for key: String, raw: String) -> NSNumber? {
        if let range = integers[key], let n = Int(raw), range.contains(n) { return NSNumber(value: n) }
        if let range = decimals[key], let n = Double(raw), n.isFinite, range.contains(n) { return NSNumber(value: n) }
        return nil
    }
}

/// Interprets declarative task templates. Imported command strings are data, not native scripts.
public enum StoryPresetTaskRunner {
    private static let token = try! NSRegularExpression(pattern:
        #"\{\$(worldInfo|historyN)\}|\{\{(?:char(?=description|personality|scenario))?(char|user|description|personality|scenario|persona|(?:xbgetvar|getvar)::([^{}]+))\}\}"#, options: .caseInsensitive)

    public static func buildMessages(for task: StoryPresetScheduledTask, session: StorySession, profile: StoryCharacterProfile,
                                     turns: [StoryTurn], worldBookEntries: [StoryWorldBookRecord],
                                     variables: [String: String]) -> [StoryModelMessage] {
        let card = session.isNarratorGeneration ? nil : profile.tavernCard, user = session.playerName
        let character = card?.promptName ?? session.characterName
        let visible = turns.filter { !$0.isSystem }
        let selected = session.isPureTavern ? visible[...] : visible.suffix(max(0, task.historyDepth ?? visible.count))
        var lines = [String]()
        for turn in selected {
            if let action = turn.userText { lines.append("\(turn.playerName ?? user): \(clean(action, task))") }
            if let narration = turn.assistantText { lines.append("\(turn.speakerName ?? character): \(clean(narration, task))") }
        }
        let depth = session.isPureTavern ? (task.historyDepth ?? lines.count) : lines.count
        let context = lines.suffix(max(0, depth)).joined(separator: "\n")
        var info = ""
        if task.includeWorldInfo {
            let applicable = worldBookEntries.filter { $0.enabled && $0.applies(to: session) }
            let guarded = Set(applicable.filter(\.spoilerGuard).map(\.content))
            info = applicable.filter { !guarded.contains($0.content) }.map(\.content).joined(separator: "\n")
        }
        let values = ["worldinfo": info, "historyn": context, "char": character, "user": user,
                      "description": card?.description ?? profile.identity, "personality": card?.personality ?? profile.personality,
                      "scenario": card?.scenario ?? "", "persona": session.personaText]

        var slots = task.scaffold
        if let index = task.specialIndex {
            let text = task.includeWorldInfo ? "{$worldInfo}\n{$historyN}" : "{$historyN}"
            slots.insert(.init(role: task.specialRoleType ?? "system", text: text), at: min(max(0, index), slots.count))
        }
        if task.userPrefEnabled, !task.userPrefText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = [task.userPrefBefore, task.userPrefText, task.userPrefAfter].joined(separator: "\n")
            slots.insert(.init(role: task.userPrefRole, text: text), at: min(max(0, task.userPrefInsertAt ?? slots.count), slots.count))
        }
        // Expand once, from the template. Braces or dollar signs in history and variables stay literal.
        var remaining = StoryBuffer.maxBytes, messages: [StoryModelMessage] = []
        for slot in slots {
            let source = slot.text as NSString
            var offset = 0, result = ""
            for m in token.matches(in: slot.text, range: NSRange(location: 0, length: source.length)) {
                let literal = source.substring(with: NSRange(location: offset, length: m.range.location - offset))
                let replacement: String
                if m.range(at: 3).location != NSNotFound {
                    replacement = StoryVariablePath.read(source.substring(with: m.range(at: 3)), in: variables) ?? ""
                } else {
                    let key = source.substring(with: m.range(at: m.range(at: 1).location == NSNotFound ? 2 : 1)).lowercased()
                    replacement = values[key] ?? ""
                }
                remaining -= literal.utf8.count + replacement.utf8.count
                guard remaining >= 0 else { return [] }
                result += literal; result += replacement; offset = NSMaxRange(m.range)
            }
            let suffix = source.substring(from: offset)
            remaining -= suffix.utf8.count
            guard remaining >= 0 else { return [] }
            messages.append(.init(role: slot.role, content: result + suffix))
        }
        return messages
    }

    private static func clean(_ text: String, _ task: StoryPresetScheduledTask) -> String {
        var result = text
        if task.cleanStripComments {
            result = result.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        }
        for tag in task.cleanBlockTags where !tag.isEmpty {
            let t = NSRegularExpression.escapedPattern(for: tag)
            for pattern in [#"(?is)<\#(t)(?:\s[^>]*)?>.*?</\#(t)>"#, #"(?is)\[\#(t)(?:\s[^\]]*)?\].*?\[/\#(t)\]"#] {
                result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
        }
        for anchor in task.cleanAnchors where !anchor.isEmpty { result = result.replacingOccurrences(of: anchor, with: "") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractionPattern(_ spelling: String) -> NSRegularExpression? {
        var pattern = spelling, options: NSRegularExpression.Options = []
        if spelling.first == "/", let end = spelling.lastIndex(of: "/"), end != spelling.startIndex {
            pattern = String(spelling[spelling.index(after: spelling.startIndex)..<end])
            let flags = spelling.suffix(from: spelling.index(after: end))
            if flags.contains("i") { options.insert(.caseInsensitive) }
            if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
            if flags.contains("m") { options.insert(.anchorsMatchLines) }
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options), regex.numberOfCaptureGroups >= 2 else { return nil }
        return regex
    }

    public static func extractTaggedVariables(from output: String, task: StoryPresetScheduledTask) -> [String: String] {
        guard let regex = extractionPattern(task.extractRegex) ?? extractionPattern(StoryPresetScheduledTask.defaultExtractRegex) else { return [:] }
        let source = output as NSString
        var values: [String: String] = [:]
        for m in regex.matches(in: output, range: NSRange(location: 0, length: source.length)) {
            guard m.range(at: 1).length > 0, m.range(at: 2).location != NSNotFound else { continue }
            let tag = source.substring(with: m.range(at: 1))
            values["\(task.name).\(tag)"] = source.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return values
    }
}
