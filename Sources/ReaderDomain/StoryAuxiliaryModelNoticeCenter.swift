import Combine
import Foundation

public struct StoryAuxiliaryModelFailure: Identifiable, Equatable, Sendable {
    public typealias Kind = StoryRequestLogRole
    enum Source: Equatable, Sendable { case preset(String), custom(StoryCustomTaskScope) }
    public let id = UUID()
    public let kind: Kind, sessionID: UUID, taskID: String?, taskName: String, modelName: String?, message: String
    let source: Source?
    public let portraitRetry: StoryPortraitRetry?

    public init(kind: Kind, sessionID: UUID, taskID: String? = nil, taskName: String, modelName: String?, error: Error,
                portraitRetry: StoryPortraitRetry? = nil, diagnostic: StoryRequestDiagnostic? = nil) {
        self.init(kind: kind, sessionID: sessionID, taskID: taskID, taskName: taskName, modelName: modelName, error: error,
                  source: nil, portraitRetry: portraitRetry, diagnostic: diagnostic)
    }
    init(kind: Kind, sessionID: UUID, taskID: String? = nil, taskName: String, modelName: String?, error: Error,
         source: Source?, portraitRetry: StoryPortraitRetry? = nil, diagnostic: StoryRequestDiagnostic? = nil) {
        self.portraitRetry = portraitRetry
        self.kind = kind; self.sessionID = sessionID; self.taskID = taskID; self.taskName = taskName
        self.modelName = modelName; self.source = source
        if let diagnostic, diagnostic.code != .other && diagnostic.code != .finished {
            message = diagnostic.failureMessage
        } else {
            message = Self.safeMessage(for: error)
        }
    }

    /// Never show an endpoint, response body, Keychain diagnostics or an arbitrary NSError description.
    public static func safeMessage(for error: Error, director: Bool = false) -> String {
        if let portrait = error as? StoryPortraitIssue { return portrait.localizedDescription }
        if let problem = error as? StoryTaskProblem { return problem.localizedDescription }
        if let transport = error as? StoryModelTransportError {
            switch transport {
            case .http(let code): return "模型服务返回 HTTP \(code)。"
            case .network, .truncated: return "连接失败或回复中断。"
            case .length: return "回复达到长度限制。"
            case .refusal: return "模型拒绝了请求。"
            case .toolCallingUnsupported, .unsupportedTools, .toolRoundLimit: return transport.localizedDescription
            default: return "未收到可用的模型回复。"
            }
        }
        if let wire = error as? StoryModelWireError { return wire.localizedDescription }
        if let vault = error as? StoryModelVaultError {
            if director, case .directSendNotApproved = vault {
                return "导演所用模型尚未允许直接发送。可在模型配置里授权，或点重试手动配图。"
            }
            if case .directSendNotApproved = vault { return "后台摘要/任务直接发送尚未开启，请在模型设置「摘要/任务」或指定档案中确认开启。" }
            return vault.localizedDescription
        }
        if let generation = error as? StoryGenerationError {
            switch generation {
            case .incomplete: return "回复缺少任务所需的内容。"
            case .budget: return "任务输入或回复超过大小限制。"
            default: return generation.localizedDescription
            }
        }
        if let connection = error as? StoryModelConnectionError {
            return connection.localizedDescription
        }
        if error is URLError { return StoryModelConnectionError(error).localizedDescription }
        if error is DecodingError { return "回复格式不符合要求。" }
        return "任务未完成，请检查配置或稍后重试。"
    }
}

@MainActor public final class StoryAuxiliaryModelNoticeCenter: ObservableObject {
    public static let shared = StoryAuxiliaryModelNoticeCenter()
    @Published public private(set) var latestFailureBySession: [UUID: StoryAuxiliaryModelFailure] = [:]
    @Published public private(set) var queuedFailuresBySession: [UUID: [StoryAuxiliaryModelFailure]] = [:]
    public func queuedFailures(for sessionID: UUID) -> [StoryAuxiliaryModelFailure] { queuedFailuresBySession[sessionID] ?? [] }
    public func report(_ failure: StoryAuxiliaryModelFailure) {
        update(Array((queuedFailures(for: failure.sessionID) + [failure]).suffix(20)), sessionID: failure.sessionID)
    }
    private func update(_ failures: [StoryAuxiliaryModelFailure], sessionID: UUID) {
        queuedFailuresBySession[sessionID] = failures.isEmpty ? nil : failures
        latestFailureBySession[sessionID] = failures.last
    }
    public func dismissFailure(id: UUID, sessionID: UUID) { update(queuedFailures(for: sessionID).filter { $0.id != id }, sessionID: sessionID) }
    public func dismissPortraitFailures(sessionID: UUID, for personID: UUID? = nil) {
        let failures = queuedFailures(for: sessionID)
        let retained = failures.filter { $0.kind != .portrait || (personID != nil && $0.taskID != personID?.uuidString) }
        if retained.count != failures.count { update(retained, sessionID: sessionID) }
    }
    public func clearFailures(sessionID: UUID) { update([], sessionID: sessionID) }
    public func clear(sessionID: UUID) { clearFailures(sessionID: sessionID) }
    func clear(sessionID: UUID, kind: StoryAuxiliaryModelFailure.Kind, taskID: String? = nil, source: StoryAuxiliaryModelFailure.Source? = nil) {
        update(queuedFailures(for: sessionID).filter { $0.kind != kind || $0.taskID != taskID || $0.source != source }, sessionID: sessionID)
    }
}
