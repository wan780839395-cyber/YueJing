import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// An extension can ask the visible theater to compose a turn. It cannot pass
/// a model configuration, an API request, a hidden message or an approval.
@MainActor
final class StoryPluginTurnRequest: ObservableObject {
    static let offers = PassthroughSubject<StoryPluginTurnRequest, Never>()
    struct Input: Sendable {
        let callID: String
        let revision: String
        let type: StoryGenerationType
        let action: String
        let tipID: UUID?
        let forceGroup: Bool
        let proposed: String?

        init?(_ payload: [String: Any], sessionID: UUID, pageID: String) {
            guard payload["type"] as? String == "generatePluginTurn",
                  Set(payload.keys).isSubset(of: ["type", "callId", "session", "pageID", "revision",
                                                 "generationType", "action", "tip", "forceGroup", "proposed"]),
                  let call = payload["callId"] as? String, call.hasPrefix(pageID + ":"),
                  payload["pageID"] as? String == pageID, payload["session"] as? String == sessionID.uuidString,
                  let revision = payload["revision"] as? String, !revision.isEmpty,
                  let name = payload["generationType"] as? String, let type = StoryGenerationType(rawValue: name),
                  [.continue, .normal, .regenerate, .swipe].contains(type),
                  let action = payload["action"] as? String, type == .normal || action.isEmpty,
                  let forced = payload["forceGroup"] as? Bool else { return nil }
            if let edit = payload["proposed"] {
                guard type == .continue, let json = edit as? String else { return nil }
                proposed = json
            } else {
                proposed = nil
            }
            if let raw = payload["tip"] as? String, let id = UUID(uuidString: raw) {
                tipID = id
            } else {
                guard type == .normal, payload["tip"] == nil || payload["tip"] is NSNull else { return nil }
                tipID = nil
            }
            callID = call
            self.revision = revision
            self.type = type
            self.action = action
            forceGroup = forced
        }
    }

    let input: Input
    let session: StorySession
    let expected: [StoryTurn]
    private let onEnd: @MainActor (String?, String?) -> Void
    private var reviewer: CheckedContinuation<Bool, Never>?
    private var cancelWork: (@MainActor () -> Void)?
    private(set) var continuation: StoryPluginContinuation?
    private(set) var claimed = false
    private(set) var finished = false
    @Published private(set) var draft: StoryGenerationDraft?
    @Published private(set) var submitting = false

    init(input: Input, session: StorySession, expected: [StoryTurn],
         onEnd: @escaping @MainActor (String?, String?) -> Void) {
        self.input = input
        self.session = session
        self.expected = expected
        self.onEnd = onEnd
    }

    func claim(_ session: StorySession, turns: [StoryTurn]) -> Bool {
        guard !claimed, !finished, self.session == session, expected == turns,
              turns.last?.id == input.tipID else { return false }
        if input.type != .normal {
            guard let tip = turns.last, tip.canContinueReply,
                  !session.heardTurn(tip).isHearingProjection else { return false }
            if let id = tip.speakerID, session.speakerID != id { return false }
        }
        if input.forceGroup {
            guard let cast = session.profile?.cast, let member = cast.speaker, member.isPresent,
                  cast.members.filter(\.isPresent).count > 1, member.id == session.speakerID else { return false }
        }
        if input.type == .continue {
            guard let last = turns.last,
                  let staged = try? StoryPluginContinuation(session: session, last: last, proposed: input.proposed) else {
                return false
            }
            continuation = staged
        }
        claimed = true
        return true
    }

    func track(_ task: Task<Void, Never>?) {
        guard !finished else { task?.cancel(); return }
        cancelWork = { task?.cancel() }
    }

    func review(_ value: StoryGenerationDraft) async -> Bool {
        guard !finished, claimed, !submitting, reviewer == nil, !Task.isCancelled,
              value.speakingSession.id == session.id, value.speakingSession.speakerID == session.speakerID,
              value.generationType == input.type, value.writesTurn else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, !finished else { continuation.resume(returning: false); return }
                reviewer = continuation
                draft = value
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func approve(_ id: UUID) {
        guard !finished, draft?.id == id, let reviewer else { return }
        self.reviewer = nil
        draft = nil
        submitting = true
        reviewer.resume(returning: true)
    }

    func cancel() {
        guard !finished else { return }
        cancelWork?()
        end(error: "AbortError")
    }

    func end(result: String? = nil, error: String? = nil) {
        guard !finished else { return }
        finished = true
        cancelWork = nil
        let pending = reviewer
        reviewer = nil
        draft = nil
        pending?.resume(returning: false)
        StoryPluginTurnCenter.shared.remove(self)
        onEnd(result, error ?? (result == nil ? "本次插件发言没有完成，请回到剧场查看。" : nil))
    }
}

@MainActor
final class StoryPluginTurnCenter: ObservableObject {
    static let shared = StoryPluginTurnCenter()
    @Published private(set) var requests: [UUID: StoryPluginTurnRequest] = [:]

    func offer(_ request: StoryPluginTurnRequest) {
        let id = request.session.id
        guard requests[id] == nil else { request.end(error: "本局已有等待处理的插件发言。"); return }
        requests[id] = request
        StoryPluginTurnRequest.offers.send(request)
        if !request.claimed { request.end(error: "当前角色、对话末条或剧场状态已改变，请重新打开面板。") }
    }

    func remove(_ request: StoryPluginTurnRequest) {
        let id = request.session.id
        if requests[id] === request { requests.removeValue(forKey: id) }
    }
}

@MainActor
struct StoryPluginTurnBar: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    @ObservedObject private var center = StoryPluginTurnCenter.shared

    var body: some View {
        if let request = center.requests[sessionID] {
            ReviewBar(request: request, appearance: appearance)
                .id(request.input.callID)
        }
    }

    private struct ReviewBar: View {
        @ObservedObject var request: StoryPluginTurnRequest
        let appearance: LibraryAppearance
        @State private var showsEdit = true

        var body: some View {
            HStack {
                ProgressView()
                Text(request.submitting ? "正在生成 · \(request.session.characterName)" :
                        "插件申请发言 · \(request.session.characterName)")
                    .font(.subheadline)
                Spacer()
                Button("取消", role: .cancel) { request.cancel() }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .sheet(item: Binding(
                get: { request.draft },
                set: { if $0 == nil, request.draft != nil { request.cancel() } }
            )) { draft in
                VStack(spacing: 0) {
                    Text("插件申请用「\(request.session.characterName)」的身份在本局发言。确认后会请求模型并保存回复。")
                        .font(.footnote).padding()
                    if let review = request.continuation?.review {
                        DisclosureGroup("插件同时申请修改末条回复", isExpanded: $showsEdit) {
                            ScrollView {
                                Text(verbatim: review).font(.footnote).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 185)
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    }
                    StoryGenerationConfirmSheet(
                        draft: draft, appearance: appearance,
                        onConfirm: { request.approve($0.id) },
                        onCancel: { request.cancel() }
                    )
                }
                .interactiveDismissDisabled()
            }
        }
    }
}
