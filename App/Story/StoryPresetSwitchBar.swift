import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// The page gets a negative result for a proposal. No script continuation,
/// native popup callback or subsequent edit can become a global activation.
@MainActor
final class StoryPresetSwitchCenter: ObservableObject {
    static let shared = StoryPresetSwitchCenter()
    struct Offer: Identifiable {
        let id = UUID()
        let request: StoryPresetSwitchRequest
        let stoppedGeneration: Bool
        let manualPage: UUID?
        let canConfirm: @MainActor () -> Bool
    }
    @Published private(set) var offer: Offer?
    private var declined: StoryPresetSwitchRequest?

    /// An automatic hook may ask on every turn. Respect a user's refusal for
    /// that source and target until this host closes or the user asks again.
    func propose(_ request: StoryPresetSwitchRequest, automatic: Bool, stopping: Bool, manualPage: UUID? = nil,
                 canConfirm: @escaping @MainActor () -> Bool = { true }) -> Bool {
        guard request.isCurrent(), request.target.canSelect, request.sourceID != request.target.id,
              !automatic || declined != request else { return false }
        if let offer, offer.request.sessionID == request.sessionID, offer.request.isCurrent() {
            guard offer.request == request else { return false }
            if !stopping || offer.stoppedGeneration { return true }
        }
        declined = nil
        offer = Offer(request: request, stoppedGeneration: stopping, manualPage: manualPage, canConfirm: canConfirm)
        return true
    }

    func decline(_ id: UUID) {
        guard let offer, offer.id == id else { return }
        declined = offer.request
        self.offer = nil
    }

    func clear(sessionID: UUID) {
        if offer?.request.sessionID == sessionID { offer = nil }
        if declined?.sessionID == sessionID { declined = nil }
    }

    func closeManualPage(_ page: UUID) {
        if offer?.manualPage == page { offer = nil }
    }
}

@MainActor
struct StoryPresetSwitchBar: View {
    let sessionID: UUID
    let service: LibraryService
    var manual = false
    var onActivated: () -> Void = {}
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @ObservedObject private var center = StoryPresetSwitchCenter.shared
    @State private var review: Confirmation?
    @State private var work: Task<Void, Never>?
    @State private var notice: String?

    private struct Confirmation: Identifiable {
        let id: UUID
        let request: StoryPresetSwitchRequest
        let snapshot: StoryPresetSwitchReview
    }

    var body: some View {
        if let offer = center.offer, offer.request.sessionID == sessionID, (offer.manualPage != nil) == manual {
            let appearance = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    YueSeal(systemImage: "arrow.left.arrow.right", appearance: appearance, size: 32)
                    Text("扩展请求切换全局预设为「\(offer.request.target.name)」")
                        .font(.subheadline.bold()).lineLimit(2)
                        .foregroundStyle(appearance.foreground)
                }
                if offer.stoppedGeneration {
                    Text("本轮请求已中止。确认使用哪个预设后请重新发送。已发出的请求可能计费。").font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                if let notice { Text(notice).font(.caption).foregroundStyle(appearance.sealAccent) }
                StoryFittingRow {
                    Button("保留当前") { center.decline(offer.id) }.buttonStyle(.bordered)
                    Button(work == nil ? "核对切换" : "正在核对…") { check(offer) }.buttonStyle(.borderedProminent)
                        .disabled(work != nil)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.subheadline)
            .tint(appearance.accent)
            .padding(12)
            .yuePaper(appearance, radius: 16)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .yueRevealTransition()
            .onDisappear { work?.cancel(); work = nil; notice = nil; review = nil }
            .alert(item: $review) { value in
                let info = value.snapshot
                let state = StoryCustomScheduledTaskStore.isMasterEnabled() ? "开启" : "关闭"
                let processors = info.processors ? "有" : "无"
                return Alert(
                    title: Text("切换为「\(value.request.target.name)」？"),
                    message: Text("影响所有使用全局预设的对话。原扩展页将关闭。新预设的提示词、正则、助手和工具将按已有权限加载，脚本可能读写对话或使用已获准的网络。\n\n任务总开关\(state) · 自动网页任务 \(info.automaticScripts) 项 · \(processors)处理器或工具 · 已授权自动模型模板 \(info.automaticModelTasks) 项。\n\n不会自动重发。"),
                    primaryButton: .default(Text("切换全局")) {
                        guard value.id == offer.id else { return }
                        check(offer, confirming: value.snapshot)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
    }

    private func check(_ offer: StoryPresetSwitchCenter.Offer, confirming prior: StoryPresetSwitchReview? = nil) {
        guard work == nil, center.offer?.id == offer.id, offer.request.sessionID == sessionID else { return }
        notice = nil
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            let snapshot = try? await service.store.reviewStoryPresetSwitch(offer.request, confirming: prior)
            guard !Task.isCancelled, center.offer?.id == offer.id, scenePhase == .active else { return }
            guard let snapshot, offer.request.isCurrent() else {
                notice = "预设或对话已变化。请保留当前选择，在预设列表重新核对。"
                return
            }
            guard prior != nil else {
                review = Confirmation(id: offer.id, request: offer.request, snapshot: snapshot)
                return
            }
            let pool = StoryPersistentWebHostPool.shared
            guard offer.canConfirm(), pool.existingHost(for: sessionID)?.canSwitchPreset != false else {
                notice = "扩展页已变化或仍在处理任务。请等待操作结束后再核对。"
                return
            }
            center.clear(sessionID: sessionID)
            pool.release(sessionID: sessionID)
            StoryHostLiveBridgeState.shared.retireManualPages(sessionID: sessionID)
            UserDefaults.standard.set(offer.request.target.id, forKey: "story.globalPresetID")
            UserDefaults.standard.set(false, forKey: "story.globalPresetDisabled")
            onActivated()
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        }
    }
}
