import Combine
import Foundation

public struct StoryPluginExecutionEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Phase: String, Codable, CaseIterable, Sendable {
        case chatChanged
        case preGeneration
        case postReply
        case scriptButton
        case toolCall
        case importCheck

        public var title: String {
            switch self {
            case .chatChanged: return "切幕/开局"
            case .preGeneration: return "发包前钩子"
            case .postReply: return "回包后处理"
            case .scriptButton: return "按钮/面板"
            case .toolCall: return "工具调用"
            case .importCheck: return "导入体检"
            }
        }
    }

    public enum Engine: String, Codable, CaseIterable, Sendable {
        case nativeDeclarative
        case jsCore
        case wkWebViewHost

        public var title: String {
            switch self {
            case .nativeDeclarative: return "原生声明"
            case .jsCore: return "JS 沙箱"
            case .wkWebViewHost: return "ST-Host WebView"
            }
        }
    }

    public enum Status: String, Codable, CaseIterable, Sendable {
        case effective
        case noOp
        case partialNetworkOnly
        case failed
        case timedOut

        public var title: String {
            switch self {
            case .effective: return "已生效"
            case .noOp: return "已运行·0改动"
            case .partialNetworkOnly: return "仅宿主可用·跳过fetch拦截"
            case .failed: return "执行报错"
            case .timedOut: return "执行超时"
            }
        }
    }

    public let id: UUID
    public let timestamp: Date
    public let sessionID: UUID?
    public let pluginID: String
    public let pluginName: String

    /// An extension ID can be author-supplied text. New browser error
    /// receipts can be linked back to the installed plugin without saving it.
    public static func browserKey(for id: String) -> String {
        "browser:" + StoryPluginBundleStorage.pluginDigest(for: id)
    }

    public static let uncommittedPreferences = "正文已保存。脚本执行异常，本轮网页设置未保存，请重新打开插件核对。"

    /// Never display free-form detail from old browser logs as a diagnostic.
    public var browserNotice: String? {
        if let scriptIssue { return scriptIssue.summary }
        if pluginID == "browser-preferences", phase == .postReply, engine == .wkWebViewHost,
           status == .failed, detailSummary == Self.uncommittedPreferences { return Self.uncommittedPreferences }
        return nil
    }

    public let phase: Phase
    public let engine: Engine
    public let status: Status
    public let durationMs: Int
    public let promptInjectionsCount: Int
    public let variableUpdatesCount: Int
    public let presetChangesCount: Int
    public let toolCallsCount: Int
    public let messageEditsCount: Int
    public let detailSummary: String
    public let networkReceipt: StoryPluginNetworkReceipt?
    public let scriptIssue: StoryRequestDiagnostic.ScriptIssue?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sessionID: UUID? = nil,
        pluginID: String,
        pluginName: String,
        phase: Phase,
        engine: Engine,
        status: Status,
        durationMs: Int = 0,
        promptInjectionsCount: Int = 0,
        variableUpdatesCount: Int = 0,
        presetChangesCount: Int = 0,
        toolCallsCount: Int = 0,
        messageEditsCount: Int = 0,
        detailSummary: String = "",
        networkReceipt: StoryPluginNetworkReceipt? = nil,
        scriptIssue: StoryRequestDiagnostic.ScriptIssue? = nil
    ) {
        self.networkReceipt = networkReceipt
        self.scriptIssue = scriptIssue
        self.id = id
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.phase = phase
        self.engine = engine
        self.status = status
        self.durationMs = max(0, durationMs)
        self.promptInjectionsCount = max(0, promptInjectionsCount)
        self.variableUpdatesCount = max(0, variableUpdatesCount)
        self.presetChangesCount = max(0, presetChangesCount)
        self.toolCallsCount = max(0, toolCallsCount)
        self.messageEditsCount = max(0, messageEditsCount)
        self.detailSummary = String(detailSummary.prefix(240))
    }

    public var effectsSummary: String {
        var parts: [String] = []
        if promptInjectionsCount > 0 { parts.append("+\(promptInjectionsCount) 注入") }
        if variableUpdatesCount > 0 { parts.append("±\(variableUpdatesCount) 变量") }
        if presetChangesCount > 0 { parts.append("\(presetChangesCount) 预设改动") }
        if toolCallsCount > 0 { parts.append("\(toolCallsCount) 工具") }
        if messageEditsCount > 0 { parts.append("\(messageEditsCount) 楼层改写") }
        if parts.isEmpty {
            return detailSummary.isEmpty ? status.title : detailSummary
        }
        return parts.joined(separator: " · ")
    }
}

/// Records real runtime execution outcomes for declarative rules, JS sandbox scripts, and ST-Host hooks
/// so users can tell immediately whether a plugin took effect, produced zero changes, or threw an error.
@MainActor
public final class StoryPluginExecutionLogCenter: ObservableObject {
    public static let shared = StoryPluginExecutionLogCenter()
    @Published public private(set) var entries: [StoryPluginExecutionEntry]

    private let defaults: UserDefaults
    private static let key = "story.pluginExecutionLog.v1"
    private static let maxEntries = 80

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([StoryPluginExecutionEntry].self, from: data) {
            entries = Array(decoded.prefix(Self.maxEntries))
        } else {
            entries = []
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.key)
        }
    }

    public func record(_ entry: StoryPluginExecutionEntry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        persist()
    }

    public nonisolated static func recordDetached(_ entry: StoryPluginExecutionEntry) {
        Task { @MainActor in
            shared.record(entry)
        }
    }

    public func latestEntry(forPluginID pluginID: String, sessionID: UUID? = nil) -> StoryPluginExecutionEntry? {
        let key = StoryPluginExecutionEntry.browserKey(for: pluginID)
        if let sessionID,
           let match = entries.first(where: { ($0.pluginID == pluginID || $0.pluginID == key) && $0.sessionID == sessionID }) {
            return match
        }
        return entries.first(where: { $0.pluginID == pluginID || $0.pluginID == key })
    }

    public func clear(sessionID: UUID? = nil) {
        if let sessionID {
            entries.removeAll { $0.sessionID == sessionID }
        } else {
            entries = []
        }
        persist()
    }
}
