import Combine
import Foundation

public enum StoryRequestLogRole: String, CaseIterable, Codable, Sendable {
    case stageSummary, scheduledTask, chat, illustration, portrait, deconstruction, opening, advisor, script, catalog
    public var title: String {
        switch self {
        case .stageSummary: return "阶段摘要"
        case .scheduledTask: return "周期任务"
        case .chat: return "主对话"
        case .illustration: return "正文配图"
        case .portrait: return "角色定妆照"
        case .deconstruction: return "拆书"
        case .opening: return "序幕"
        case .advisor: return "参谋"
        case .script: return "脚本"
        case .catalog: return "模型目录"
        }
    }
}

public struct StoryRequestLogEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable { case succeeded, failed, cancelled }
    public enum Category: String, Codable, Sendable { case network, configuration, response, other }
    public let id: UUID, timestamp: Date, sessionID: UUID?, role: StoryRequestLogRole, status: Status, durationMs: Int?, errorCategory: Category?
    // Labels are derived from fixed enums, never from imported scripts, user input or provider output.
    public var taskName: String { role.title }
    public var modelName: String? { nil }
    public var safeMessage: String {
        switch errorCategory {
        case .network: return "连接失败。"
        case .configuration: return "模型配置不可用。"
        case .response: return "未得到有效回复。"
        case .other: return "任务失败。"
        case nil: return status == .cancelled ? "已取消。" : "已完成。"
        }
    }
}

@MainActor public final class StoryRequestLogCenter: ObservableObject {
    public static let shared = StoryRequestLogCenter()
    @Published public private(set) var entries: [StoryRequestLogEntry]
    private let defaults: UserDefaults
    private static let key = "story.requestLog.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = Array((defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([StoryRequestLogEntry].self, from: $0) } ?? []).prefix(100))
    }
    private func persist() { defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key) }
    private func record(_ sessionID: UUID?, _ role: StoryRequestLogRole, _ status: StoryRequestLogEntry.Status, _ durationMs: Int?, _ category: StoryRequestLogEntry.Category? = nil) {
        entries.insert(.init(id: UUID(), timestamp: Date(), sessionID: sessionID, role: role, status: status, durationMs: durationMs, errorCategory: category), at: 0)
        if entries.count > 100 { entries.removeLast() }; persist()
    }
    public func recordSuccess(sessionID: UUID?, role: StoryRequestLogRole, durationMs: Int? = nil) { record(sessionID, role, .succeeded, durationMs) }
    public func recordCancelled(sessionID: UUID?, role: StoryRequestLogRole, durationMs: Int? = nil) { record(sessionID, role, .cancelled, durationMs) }
    public func recordFailure(sessionID: UUID?, role: StoryRequestLogRole, error: Error, durationMs: Int? = nil) {
        let category: StoryRequestLogEntry.Category = error is URLError ? .network : error is StoryModelVaultError ? .configuration : (error is StoryModelTransportError || error is DecodingError) ? .response : .other
        record(sessionID, role, .failed, durationMs, category)
    }
    public func clearAll() { entries = []; defaults.removeObject(forKey: Self.key) }
    public func clear(sessionID: UUID) { entries.removeAll { $0.sessionID == sessionID }; persist() }
}

enum StoryRequestMeasure {
    static func run<T: Sendable>(sessionID: UUID?, role: StoryRequestLogRole, isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T) async throws -> T {
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        do {
            let value = try await operation()
            await StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: role, durationMs: elapsed())
            return value
        } catch {
            if error is CancellationError || Task.isCancelled {
                await StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: role, durationMs: elapsed())
            } else {
                await StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: role, error: error, durationMs: elapsed())
            }
            throw error
        }
    }
}
