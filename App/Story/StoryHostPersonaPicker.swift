import Foundation
import ReaderDomain
import SwiftUI

struct StoryHostPersonaOffer: Identifiable {
    let id: UUID
    let document: String
    let session: StorySession
    let selected: Set<UUID>
}

@MainActor
struct StoryHostPersonaPicker: View {
    let offer: StoryHostPersonaOffer
    let apply: @MainActor (Set<UUID>) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID>
    @State private var request: Task<Void, Never>?
    @State private var failure: String?

    init(offer: StoryHostPersonaOffer, apply: @escaping @MainActor (Set<UUID>) async throws -> Void) {
        self.offer = offer
        self.apply = apply
        var initial = offer.selected
        if let id = offer.session.profile?.cast?.personaID { initial.insert(id) }
        _selected = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let cast = offer.session.profile?.cast {
                    Section {
                        Text("本页所有已启用的脚本都能读取所选身份的名称和简介。若已授权联网，脚本可能把资料发到外部。")
                        Text("分享时包含当前身份。脚本若请求切换，你仍需单独确认。")
                    }
                    Section("本局身份") {
                        ForEach(Array(cast.personas.enumerated()), id: \.element.id) { index, person in
                            Toggle(isOn: binding(person.id)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(index + 1) · \(person.name)")
                                    if person.id == cast.personaID {
                                        Text("当前使用").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !person.description.isEmpty {
                                        Text(person.description).font(.footnote)
                                    }
                                }
                            }
                            .disabled(person.id == cast.personaID)
                        }
                    }
                    Section {
                        Button("分享所选身份") { save(selected) }
                        if !offer.selected.isEmpty {
                            Button("停止共享", role: .destructive) { save([]) }
                        }
                    } footer: {
                        Text("仅在此页有效。切换身份、离开前台、开始生成或关闭面板后授权结束。已读内容无法收回。")
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                }
            }
            .disabled(request != nil)
            .navigationTitle("向本页面分享身份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { request?.cancel(); dismiss() }
                        .disabled(request != nil)
                }
            }
            .interactiveDismissDisabled(request != nil)
            .onDisappear { request?.cancel() }
        }
    }

    private func binding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { include in
            if include { selected.insert(id) } else { selected.remove(id) }
        })
    }

    private func save(_ ids: Set<UUID>) {
        guard request == nil else { return }
        request = Task { @MainActor in
            defer { request = nil }
            do {
                try await apply(ids)
                if !Task.isCancelled { dismiss() }
            } catch {
                failure = "当前页面或身份已有变化，请关闭后重新选择。"
            }
        }
    }
}

@MainActor
enum StoryHostPersonaReview {
    static let didChange = Notification.Name("StoryHostPersonaReview.didChange")

    static func confirm(_ change: StoryPluginPersonaGrant.Change, sessionID: UUID) async throws {
        let ticket = UUID()
        let summary = """
        当前身份
        \(change.previous.name)

        目标身份 · 本局第 \(change.position) 位
        \(change.target.name)
        \(change.target.description)

        本局后续生成将采用目标身份及其适用的设定和世界书。不会修改全局默认身份或其他分支。保存后扩展页将重新载入，本次分享结束。
        """
        let approved: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                guard !Task.isCancelled else { reply.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: ticket, sessionID: sessionID, presentWhenInteractive: true,
                    title: "允许插件切换本局身份？", message: summary, kind: .persona,
                    defaultInput: "", okTitle: "切换本局身份", cancelTitle: "拒绝"
                ) { allowed, _ in reply.resume(returning: allowed) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(ticket) }
        }
        guard approved, !Task.isCancelled else { throw CancellationError() }
    }
}
