import Combine
import Foundation

public struct StoryAuxiliaryModelFailure: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case stageSummary, scheduledTask }
    enum Source: Equatable, Sendable { case preset(String), custom(StoryCustomTaskScope) }
    public let id = UUID()
    public let kind: Kind, sessionID: UUID, taskID: String?, taskName: String, modelName: String?, message: String
    let source: Source?

    init(kind: Kind, sessionID: UUID, taskID: String? = nil, taskName: String, modelName: String?, error: Error, source: Source? = nil) {
        self.kind = kind; self.sessionID = sessionID; self.taskID = taskID; self.taskName = taskName
        self.modelName = modelName; self.source = source
        message = Self.safeMessage(for: error)
    }

    /// Never show an endpoint, response body, Keychain diagnostics or an arbitrary NSError description.
    public static func safeMessage(for error: Error) -> String {
        if let transport = error as? StoryModelTransportError {
            switch transport {
            case .http(let code): return "模型服务返回 HTTP \(code)。"
            case .network, .truncated: return "连接失败或回复中断。"
            case .length: return "回复达到长度限制。"
            case .refusal: return "模型拒绝了请求。"
            default: return "未收到可用的模型回复。"
            }
        }
        if let vault = error as? StoryModelVaultError { return vault.localizedDescription }
        if let generation = error as? StoryGenerationError {
            switch generation {
            case .incomplete: return "回复缺少任务所需的内容。"
            case .budget: return "任务输入或回复超过大小限制。"
            default: return generation.localizedDescription
            }
        }
        if error is URLError { return "无法连接模型服务。" }
        if error is DecodingError { return "回复格式不符合要求。" }
        return "任务未完成，请检查配置或稍后重试。"
    }
}

@MainActor public final class StoryAuxiliaryModelNoticeCenter: ObservableObject {
    public static let shared = StoryAuxiliaryModelNoticeCenter()
    @Published public private(set) var latestFailureBySession: [UUID: StoryAuxiliaryModelFailure] = [:]
    public func report(_ failure: StoryAuxiliaryModelFailure) { latestFailureBySession[failure.sessionID] = failure }
    public func clear(sessionID: UUID) { latestFailureBySession.removeValue(forKey: sessionID) }
    func clear(sessionID: UUID, kind: StoryAuxiliaryModelFailure.Kind, taskID: String? = nil, source: StoryAuxiliaryModelFailure.Source? = nil) {
        guard let failure = latestFailureBySession[sessionID], failure.kind == kind, failure.taskID == taskID, failure.source == source else { return }
        clear(sessionID: sessionID)
    }
}
