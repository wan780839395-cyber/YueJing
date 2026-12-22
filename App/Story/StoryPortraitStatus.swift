import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// Keep the full archive record out of the theater view's inline SwiftUI state.
final class StoryPortraitTarget: Identifiable, Sendable {
    let sheet: StoryCharacterVisualSheet
    var id: UUID { sheet.id }
    init(_ sheet: StoryCharacterVisualSheet) { self.sheet = sheet }
}

@MainActor
struct StoryPortraitAutoToggle: View {
    // Initialize before the paired illustration toggle can write to the old shared key.
    @AppStorage(StoryImageRuntimeSettings.autoPortraitKey)
    private var enabled = StoryImageRuntimeSettings.autoPortraitEnabled()

    var body: some View {
        Toggle(isOn: Binding(get: { enabled }, set: { StoryImageRuntimeSettings.setAutoPortraitEnabled($0) })) {
            VStack(alignment: .leading, spacing: 4) {
                Label("首次自动定妆", systemImage: "person.crop.rectangle")
                Text("资料就绪时为新人物绘制第一张身份照。换装、白发、年龄和画风变化都不会自动重画。换了身体会先问你。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("story.settings.autoFirstPortrait")
    }
}

@MainActor
struct StoryPortraitStatusLine: View {
    let sessionID: UUID
    let sheet: StoryCharacterVisualSheet
    let appearance: LibraryAppearance

    @ObservedObject private var coordinator = StoryCharacterAutoPortraitCoordinator.shared
    @AppStorage(StoryImageRuntimeSettings.autoPortraitKey)
    private var enabled = StoryImageRuntimeSettings.autoPortraitEnabled()
    @State private var missingFile = false
    @State private var configured: Bool?
    @State private var configRevision = 0

    private var progress: StoryCharacterAutoPortraitCoordinator.Progress? {
        coordinator.progress(sessionID: sessionID, id: sheet.id)
    }

    private var missing: [String] {
        sheet.missingPortraitDetails(profile: sheet.isProtagonist ? coordinator.profile(sessionID: sessionID) : nil)
    }

    private var retry: StoryPortraitRetry? {
        let profile = sheet.isProtagonist ? coordinator.profile(sessionID: sessionID) : nil
        guard progress == nil, configured == true, sheet.canManuallyDrawPortrait(profile: profile) else { return nil }
        if sheet.portrait.failedMethod?.usesReference == true && (missingFile || !StoryInlineImageGuidance.sendReferenceImages()) {
            return nil
        }
        return sheet.portraitRetry
    }

    private var message: String {
        if let progress { return progress == .waiting ? "定妆排队中" : "正在绘制定妆照" }
        if sheet.portraitRequiresApproval {
            return sheet.portraitDecision == .declined
                ? "已选择不为新身体定妆，旧照已停用" : "换了身体，等待你确认定妆"
        }
        if sheet.portraitCandidate != nil { return "候选照已就绪，等待你采用" }
        if let failure = sheet.portraitFailure { return "定妆未完成。\(failure)" }
        if missingFile { return "原照片已失效，请到定妆室重新选图或重画" }
        if sheet.portraitDisplayPath != nil { return sheet.portraitLocked ? "身份照已锁定" : "当前身份照已固定" }
        if sheet.bodyIdentity != nil { return "已同意另行定妆，可到定妆室选择新照片" }
        if sheet.portrait.firstRequest == .attempted { return "上次定妆已中断，请确认后再试" }
        if sheet.portrait.firstRequest == .restored { return "分支或回溯不会重复发送定妆请求，可到定妆室单独绘制" }
        if !enabled { return "首次自动定妆已关闭" }
        if !StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID) { return "纯酒馆模式仅手动定妆" }
        if !sheet.locked { return "角色形象管理已关闭" }
        if !sheet.canStartFirstPortrait { return "可在定妆室手动选图或绘制" }
        if !missing.isEmpty { return "待补资料 · " + missing.joined(separator: "、") + "（也可在定妆室直接绘制）" }
        if configured == false { return "请先配置生图模型" }
        if sheet.portrait.firstRequest == .pending { return "待定妆 · 同时就绪的人物按初次登场顺序排队" }
        return "尚无定妆照，可在定妆室单独绘制"
    }

    var body: some View {
        if sheet.dossier.isKnown {
            HStack(alignment: .center, spacing: 8) {
                if progress != nil { ProgressView().controlSize(.small) }
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(sheet.portraitFailure != nil || missingFile ? appearance.sealAccent : appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let retry {
                    Button("单独重试") {
                        coordinator.retryFailedPortraits(sessionID: sessionID, retry: retry)
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 44)
                    .accessibilityLabel("重试\(sheet.name)的定妆照")
                    .accessibilityIdentifier("story.portraits.retry.\(sheet.id.uuidString)")
                }
            }
            .accessibilityIdentifier("story.portraits.status.\(sheet.id.uuidString)")
            .task(id: "\(sheet.id)-\(sheet.portraitDisplayPath ?? "")-\(configRevision)") {
                let result = await StoryPortraitWork.status(sheet)
                guard !Task.isCancelled else { return }
                missingFile = result.missingFile
                configured = result.configured
            }
            .onReceive(NotificationCenter.default.publisher(for: StoryImageRuntimeSettings.didChange)
                .receive(on: DispatchQueue.main)) { _ in
                configRevision &+= 1
            }
        }
    }
}

/// One passive notice per known replacement body. Showing it and opening the
/// studio both cost zero requests. Only the explicit draw button authorizes one.
@MainActor
struct StoryPortraitBodyNotice: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let store: LibraryStore?

    @State private var displayed: StoryPortraitTarget?
    @State private var selected: StoryPortraitTarget?
    @State private var revision = 0
    @State private var busy = false
    @State private var configured = false
    private struct Failure {
        let personID: UUID
        let bodyID: UUID?
        let message: String
    }
    @State private var failure: Failure?
    @ObservedObject private var coordinator = StoryCharacterAutoPortraitCoordinator.shared

    var body: some View {
        VStack(spacing: 0) {
            if let person = displayed?.sheet {
                content(person)
                    .padding(12)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityIdentifier("story.portraits.bodyNotice")
                    .task(id: person.bodyIdentity) { await recordPresentation(person) }
            }
        }
        .task(id: "\(sessionID)-\(store != nil)-\(revision)") {
            guard let store else { displayed = nil; return }
            coordinator.attach(store, sessionID: sessionID)
            await refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryCharacterVisualStore.peopleDidChange)
            .receive(on: DispatchQueue.main)) { note in
            if (note.object as? UUID) == sessionID { revision &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryImageRuntimeSettings.didChange)
            .receive(on: DispatchQueue.main)) { _ in
            coordinator.resumePending(sessionID: sessionID)
            if displayed != nil { revision &+= 1 }
        }
        .onReceive(coordinator.$lastUpdatedToken.dropFirst()) { _ in
            if displayed != nil && !busy { revision &+= 1 }
        }
        .sheet(item: $selected, onDismiss: { revision &+= 1 }) { target in
            let person = target.sheet
            StoryPortraitStudioSheet(sessionID: sessionID, sheet: person, protagonistName: person.isProtagonist ? person.name : "",
                                     profile: person.isProtagonist ? coordinator.profile(sessionID: sessionID) : nil,
                                     worldGenre: coordinator.genre(sessionID: sessionID), appearance: appearance)
        }
    }

    private func content(_ person: StoryCharacterVisualSheet) -> some View {
        let drawing = coordinator.progress(sessionID: sessionID, id: person.id) != nil
        let ready = configured && person.canManuallyDrawPortrait() && !drawing
        return VStack(alignment: .leading, spacing: 6) {
            Label("「\(person.name)」换了身体，要另行定妆吗？", systemImage: "person.crop.rectangle")
                .font(.subheadline.weight(.semibold))
            Text(drawing ? "定妆正在处理中，你可以继续玩。完成前不会重复请求。" :
                 ready ? "保留旧照，绘制时不发送旧照。只请求一次，成功即采用。" :
                     "旧照已停用并保留。可先在定妆室核对资料或选择本地照片。")
                .font(.footnote).foregroundStyle(appearance.secondary)
            if let failure, failure.personID == person.id, failure.bodyID == person.bodyIdentity {
                Text(failure.message).font(.footnote).foregroundStyle(appearance.sealAccent)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions(person, ready: ready) }
                    .fixedSize(horizontal: true, vertical: false)
                Menu("定妆选项") { actions(person, ready: ready) }
            }
            .tint(appearance.accent)
            .disabled(busy || person.portraitNeedsConsent)
        }
        .foregroundStyle(appearance.foreground)
    }

    @ViewBuilder private func actions(_ person: StoryCharacterVisualSheet, ready: Bool) -> some View {
        Button("暂不定妆") { answer(.decline, person: person) }
            .buttonStyle(.borderless)
        Button("查看资料") { selected = StoryPortraitTarget(person) }
            .buttonStyle(.borderless)
        if ready {
            Button("绘制一张") { answer(.approve, person: person) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("story.portraits.drawNewBody")
        }
    }

    private func refresh() async {
        guard !busy, selected == nil else { return }
        if let displayed = displayed?.sheet, let bodyID = displayed.bodyIdentity,
           let current = await StoryPortraitWork.saved(sessionID, id: displayed.id),
           let store, (try? await store.checkPortraitOwner(sessionID: sessionID, person: current, requiresEnhancements: true)) != nil,
           current.bodyIdentity == bodyID, current.portraitDecision == .offered || current.portraitNeedsConsent,
           current.portraitDisplayPath == nil, !current.dossier.isArchived, current.dossier.life != .deceased {
            let status = await StoryPortraitWork.status(current)
            if !Task.isCancelled && !busy {
                configured = status.configured
                self.displayed = StoryPortraitTarget(current)
            }
            return
        }
        guard !Task.isCancelled, !busy else { return }
        displayed = nil
        configured = false
        guard let next = await StoryPortraitWork.firstNotice(sessionID), !Task.isCancelled else { return }
        let status = await StoryPortraitWork.status(next)
        guard !Task.isCancelled else { return }
        configured = status.configured
        displayed = StoryPortraitTarget(next)
    }

    private func recordPresentation(_ person: StoryCharacterVisualSheet) async {
        guard person.portraitNeedsConsent else { return }
        busy = true
        defer { busy = false }
        do {
            let shown = try await StoryPortraitWork.update(.offered, sheet: person, sessionID: sessionID)
            if !Task.isCancelled { displayed = StoryPortraitTarget(shown) }
        } catch is CancellationError { }
        catch {
            // Another edit may have arrived between the notice appearing and the save.
            displayed = nil
            if error as? StoryPortraitIssue == .stale { revision &+= 1 }
        }
    }

    private func answer(_ action: StoryPortraitAction, person: StoryCharacterVisualSheet) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                if case .approve = action {
                    _ = try await coordinator.drawApprovedBody(sessionID: sessionID, sheet: person)
                } else {
                    _ = try await StoryPortraitWork.update(action, sheet: person, sessionID: sessionID)
                }
                displayed = nil
                failure = nil
                coordinator.updated()
                revision &+= 1
            } catch {
                failure = Failure(personID: person.id, bodyID: person.bodyIdentity, message: StoryPortraitWork.message(error))
                revision &+= 1
            }
        }
    }
}
