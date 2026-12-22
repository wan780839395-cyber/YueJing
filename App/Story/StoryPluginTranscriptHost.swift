import Combine
import Foundation
import ReaderDomain

/// One explicit transcript operation per presented, trusted document. This
/// object owns cancellation and review, never the web view or a copy of chat.
@MainActor
final class StoryPluginTranscriptHost {
    struct Request {
        let callID: String
        let revision: String
        let body: Data?

        init?(_ message: [String: Any], callID: String, sessionID: UUID, saving: Bool) {
            guard Set(message.keys).isSubset(of: ["type", "callId", "pageID", "session", "revision", "body"]),
                  let id = message["session"] as? String, UUID(uuidString: id) == sessionID,
                  let revision = message["revision"] as? String, !revision.isEmpty else { return nil }
            if saving {
                guard let source = message["body"] as? String, !source.isEmpty else { return nil }
                body = Data(source.utf8)
            } else {
                guard message["body"] == nil else { return nil }
                body = nil
            }
            self.callID = callID
            self.revision = revision
        }
    }

    /// The theater owns the original turns. Do not retain them in a shared
    /// @Published slot or hand them to other script pages.
    struct Change: Sendable {
        let sessionID: UUID
        let previousTip: UUID?
        let turns: [StoryTurn]?
    }
    static let changes = PassthroughSubject<Change, Never>()

    enum Failure: Error {
        case unavailable, cancelled, changed

        var message: String {
            switch self {
            case .unavailable: "仅可在当前对话的扩展面板空闲时操作聊天记录。"
            case .cancelled: "已取消这次聊天记录操作。"
            case .changed: "当前对话、插件或请求内容无法核对。请重新打开扩展面板后重试。"
            }
        }
    }

    private var active: (ticket: UUID, callID: String)?
    private var task: Task<Void, Never>?
    var busy: Bool { active != nil }

    func isCurrent(_ ticket: UUID) -> Bool {
        active?.ticket == ticket && !Task.isCancelled
    }

    func begin(_ request: Request,
               run: @escaping @MainActor (UUID) async throws -> String,
               reply: @escaping @MainActor (String, String?) async -> Void) {
        guard active == nil else { return }
        let ticket = UUID()
        active = (ticket, request.callID)
        task = Task { @MainActor [weak self] in
            guard let self, self.isCurrent(ticket) else { return }
            let result: (String, String?)
            do { result = (try await run(ticket), nil) }
            catch { result = ("null", ((error as? Failure) ?? .changed).message) }
            guard self.isCurrent(ticket) else { return }
            // A continuation in the page can immediately read after saving.
            // Release the ticket before the WebKit call resolves its promise.
            self.active = nil
            self.task = nil
            await reply(result.0, result.1)
        }
    }

    @discardableResult
    func cancel() -> String? {
        guard let active else { return nil }
        self.active = nil
        task?.cancel()
        task = nil
        StoryHostPopupCenter.shared.cancelRequest(active.ticket)
        return active.callID
    }

    func confirm(_ review: StoryPluginTranscriptReview, for session: StorySession, ticket: UUID) async throws {
        guard isCurrent(ticket) else { throw Failure.cancelled }
        if StoryTavernOpenPermissions.isEnabled() { return }
        let approved: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard isCurrent(ticket) else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: ticket, sessionID: session.id, presentWhenInteractive: true,
                    title: "核对聊天记录修改", message: "本局 \(session.bookTitle)\n玩家 \(session.playerName)\n\n" + review.message,
                    kind: .transcript, defaultInput: "", okTitle: "允许本次修改", cancelTitle: "不修改"
                ) { accepted, _ in continuation.resume(returning: accepted) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(ticket) }
        }
        guard approved, isCurrent(ticket) else { throw Failure.cancelled }
    }
}
