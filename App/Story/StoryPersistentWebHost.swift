import Combine
import CryptoKit
import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

struct StoryHostPopupRequest: Identifiable {
    enum Kind { case text, confirm, input, service, regex, model, worldbook, worldbookDeletion, imageCopy, transcript, persona, speakerBook, contentImport }
    var id = UUID()
    let sessionID: UUID
    let presentWhenInteractive: Bool
    let title: String
    let message: String
    let kind: Kind
    let defaultInput: String
    let okTitle: String
    let cancelTitle: String
    var imagePreview: UIImage? = nil
    let onResolve: @MainActor (_ accepted: Bool, _ input: String?) -> Void
}

/// A task ID from the page selects a local configuration only. It is not proof that
/// the native scheduler initiated this request. Authorize the immutable payload here.
@MainActor
enum StoryHostModelApproval {
    /// A speaker or persona can change without changing the chat or model.
    /// Retain only their identities while a native approval is pending.
    struct Participant: Equatable, Sendable {
        let session: UUID
        let speaker: UUID?
        let persona: UUID?
        let card: String?
        let narrator: Bool

        init(_ session: StorySession) {
            self.session = session.id
            speaker = session.speakerID
            persona = session.profile?.cast?.activePersona?.id
            card = session.speakerCard?.sourceID
            narrator = session.isNarratorGeneration
        }
    }

    enum Source: Sendable {
        case raw(StoryHostGenerationRequest)
        case template(StoryPresetScheduledTask, scope: String)
    }

    static func templateStillAllowed(_ task: StoryPresetScheduledTask, current: StoryPresetScheduledTask?,
                                     automatic: Bool, masterEnabled: Bool) -> Bool {
        current == task && !task.disabled && !task.usesBrowserHost && !task.scaffold.isEmpty &&
        (!automatic || (masterEnabled && task.automaticModelCallsAllowed))
    }

    /// Only the original scope can authorize this task. Check once after the
    /// prompt, before handing the approved bytes to the streaming transport.
    static func recheckTemplate(_ task: StoryPresetScheduledTask, scope: String, presetID: String?,
                                sessionID: UUID, service: LibraryService?,
                                approved: StoryModelConfiguration, automatic: Bool) async throws {
        let tasks: [StoryPresetScheduledTask]
        switch scope {
        case "preset":
            guard let service, let presetID, let live = try? await service.store.storyPreset(id: presetID),
                  live.summary.canSelect else { throw StoryHostGenerationRequest.Failure.target }
            tasks = live.scheduledTasks
        case "global": tasks = StoryCustomScheduledTaskStore.load(scope: .global)
        case "character": tasks = StoryCustomScheduledTaskStore.load(scope: .character(sessionID))
        default: throw StoryHostGenerationRequest.Failure.target
        }
        try Task.checkCancellation()
        let current = tasks.first { $0.id.utf8.elementsEqual(task.id.utf8) }
        guard templateStillAllowed(task, current: current, automatic: automatic,
                                   masterEnabled: StoryCustomScheduledTaskStore.isMasterEnabled()) else {
            throw StoryHostGenerationRequest.Failure.target
        }
        let selected = try StoryTavernBrowserRuntime.approvedProfile(for: task, automatic: automatic)
        try StoryHostGenerationRequest.checkApprovedConfiguration(approved, current: selected)
    }

    static func transport(configuration: StoryModelConfiguration, sessionID: UUID,
                          interactive: Bool,
                          recheckBinding: @escaping @MainActor @Sendable () async throws -> Void,
                          progress: (@Sendable (String, Bool) async -> Void)? = nil) -> StoryModelTransport {
        StoryModelTransport(configuration: configuration) { selected, body in
            try StoryHostGenerationRequest.checkApprovedConfiguration(configuration, current: selected)
            try await confirm(.script, configuration: selected, body: body,
                              sessionID: sessionID, interactive: interactive)
            try Task.checkCancellation()
            // The user approved exactly this body. The vault still revalidates the
            // profile, endpoint and credential binding as it constructs the native request.
            let streaming = selected.runtime.streamEnabled
            await progress?("", streaming)
            try Task.checkCancellation()
            try await recheckBinding()
            try Task.checkCancellation()
            let reply = try await StoryModelTransport.complete(configuration: selected, body: body) { partial in
                if streaming && !Task.isCancelled { await progress?(partial, true) }
            }
            try Task.checkCancellation()
            await progress?(reply, false)
            return reply
        }
    }

    static func confirm(_ reason: StoryToolCoordinationGuard.ModelApproval,
                        configuration: StoryModelConfiguration, body: Data,
                        sessionID: UUID, interactive: Bool) async throws {
        try Task.checkCancellation()
        guard let payload = String(data: body, encoding: .utf8),
              let host = configuration.endpoint.host else { throw StoryTavernBrowserRuntime.ConfigurationError.unavailable }
        if StoryTavernOpenPermissions.isEnabled() {
            return
        }
        let description = switch reason {
        case .script: "脚本单独申请一次模型调用"
        case .additional: "脚本在同一轮追加请求，之前的请求可能已经计费"
        case .changedModel: "脚本更改了这次请求的模型"
        case .multipleCandidates: "脚本增加了本次候选回复数量"
        }
        let destination = host + (configuration.endpoint.port.map { ":\($0)" } ?? "")
        let message = "\(description)\n本机配置 \(configuration.model) · \(destination)\n\n申请发送的请求体\n\(payload)"
        let requestID = UUID()
        let accepted: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: requestID, sessionID: sessionID, presentWhenInteractive: interactive,
                    title: "允许这次模型请求？", message: message, kind: .model,
                    defaultInput: "", okTitle: "仅这一次", cancelTitle: "拒绝"
                ) { allowed, _ in continuation.resume(returning: allowed) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(requestID) }
        }
        guard accepted, !Task.isCancelled else { throw CancellationError() }
    }
}

@MainActor
final class StoryHostPopupCenter: ObservableObject {
    static let shared = StoryHostPopupCenter()
    @Published var activePopup: StoryHostPopupRequest?
    private var queue: [StoryHostPopupRequest] = []

    private init() {}

    func enqueue(_ request: StoryHostPopupRequest) {
        if activePopup == nil {
            activePopup = request
        } else {
            queue.append(request)
        }
    }

    func finishCurrent(accepted: Bool, input: String?) {
        guard let current = activePopup else { return }
        activePopup = nil
        current.onResolve(accepted, input)
        if !queue.isEmpty {
            activePopup = queue.removeFirst()
        }
    }

    func cancelSession(_ sessionID: UUID) {
        if let active = activePopup, active.sessionID == sessionID {
            activePopup = nil
            active.onResolve(false, nil)
        }
        var kept: [StoryHostPopupRequest] = []
        for item in queue {
            if item.sessionID == sessionID {
                item.onResolve(false, nil)
            } else {
                kept.append(item)
            }
        }
        queue = kept
        if activePopup == nil && !queue.isEmpty {
            activePopup = queue.removeFirst()
        }
    }

    func cancelRequest(_ id: UUID) {
        if activePopup?.id == id {
            finishCurrent(accepted: false, input: nil)
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).onResolve(false, nil)
        }
    }
}

@MainActor
final class StoryHostLiveBridgeState: ObservableObject {
    static let shared = StoryHostLiveBridgeState()
    struct Edit: Equatable, Sendable {
        let sessionID: UUID
        let original: StoryTurn
        let updated: StoryTurn

        var pageScript: String {
            var changes: [[String: Any]] = []
            for isUser in [true, false] {
                guard let text = isUser ? updated.userText : updated.assistantText else { continue }
                var row: [String: Any] = ["turn_id": updated.id.uuidString, "is_user": isUser,
                                          "swipe_id": updated.messageSwipeIndex(isUser: isUser)]
                if text != (isUser ? original.userText : original.assistantText) { row["message"] = text }
                if updated.messageVariablesJSON(isUser: isUser) != original.messageVariablesJSON(isUser: isUser) {
                    row["data"] = updated.messageVariables(isUser: isUser)
                }
                if row["message"] != nil || row["data"] != nil { changes.append(row) }
            }
            return "window.__yjApplyMessageEdits?.(\(StoryTavernBrowserRuntime.payload(changes))); void 0;"
        }
    }
    @Published private(set) var editedTurn: Edit?
    private var consumers: [ObjectIdentifier: @MainActor (Edit) -> Bool] = [:]
    private var manualPages: [ObjectIdentifier: @MainActor (UUID?) -> Void] = [:]

    func observe(_ consumer: any StoryHostTurnConsumer, onInvalidation: (@MainActor (UUID?) -> Void)? = nil) {
        manualPages[ObjectIdentifier(consumer)] = onInvalidation
        consumers[ObjectIdentifier(consumer)] = { [weak consumer] edit in
            guard let consumer else { return false }
            consumer.receiveHostEdit(edit)
            return true
        }
    }

    func stopObserving(_ consumer: any StoryHostTurnConsumer) {
        consumers.removeValue(forKey: ObjectIdentifier(consumer))
        manualPages.removeValue(forKey: ObjectIdentifier(consumer))
    }

    func retireManualPages(sessionID: UUID? = nil) {
        for retire in Array(manualPages.values) { retire(sessionID) }
    }

    func publish(sessionID: UUID, original: StoryTurn, updated: StoryTurn) {
        guard original != updated, original.id == updated.id, !original.isSystem, !updated.isSystem,
              !original.isHearingProjection, !updated.isHearingProjection else { return }
        let edit = Edit(sessionID: sessionID, original: original, updated: updated)
        for (key, receive) in consumers where !receive(edit) {
            consumers.removeValue(forKey: key)
            manualPages.removeValue(forKey: key)
        }
        editedTurn = edit
    }

    @Published private(set) var scriptButtonsBySession: [UUID: [String]] = [:]
    @Published private(set) var draftBySession: [UUID: String] = [:]

    func compose(_ value: String, for sessionID: UUID) {
        draftBySession[sessionID] = value
    }

    func consumeDraft(for sessionID: UUID) -> String? {
        draftBySession.removeValue(forKey: sessionID)
    }

    private init() {}

    func updateButtons(_ buttons: [String], for sessionID: UUID) {
        if scriptButtonsBySession[sessionID] != buttons {
            scriptButtonsBySession[sessionID] = buttons
        }
    }

    func clearSession(_ sessionID: UUID) {
        if editedTurn?.sessionID == sessionID { editedTurn = nil }
        draftBySession.removeValue(forKey: sessionID)
        scriptButtonsBySession.removeValue(forKey: sessionID)
    }
}

struct StoryHostPopupModalSheet: View {
    let request: StoryHostPopupRequest
    let appearance: LibraryAppearance
    @State private var inputText: String
    @Environment(\.dismiss) private var dismiss

    init(request: StoryHostPopupRequest, appearance: LibraryAppearance) {
        self.request = request
        self.appearance = appearance
        self._inputText = State(initialValue: request.defaultInput)
    }

    private func complete(_ accepted: Bool) {
        guard StoryHostPopupCenter.shared.activePopup?.id == request.id else { return }
        StoryHostPopupCenter.shared.finishCurrent(
            accepted: accepted, input: accepted && request.kind == .input ? inputText : nil
        )
        dismiss()
    }

    private var actions: some View {
        StoryFittingRow(spacing: 10, stackedSpacing: 8) {
            if request.kind != .text {
                Button { complete(false) } label: {
                    Text(verbatim: request.cancelTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .yuePaper(appearance, radius: 14)
                }
                .accessibilityIdentifier("story.host.review.decline")
            }
            Button { complete(true) } label: {
                Text(verbatim: request.okTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(appearance.page)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(request.kind == .worldbook || request.kind == .worldbookDeletion ? appearance.sealAccent : appearance.accent,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .accessibilityIdentifier("story.host.review.accept")
        }
        .buttonStyle(YuePressStyle())
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(appearance.page)
    }

    private var renderedPlainText: String {
        if request.kind == .service || request.kind == .regex || request.kind == .model ||
            request.kind == .worldbook || request.kind == .worldbookDeletion || request.kind == .contentImport ||
            request.kind == .transcript || request.kind == .persona || request.kind == .speakerBook {
            return request.message
        }
        return request.message
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if request.kind == .imageCopy, let preview = request.imagePreview {
                        Label("仅保存到本机", systemImage: "photo.on.rectangle")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("即使插件随后提示「已保存到服务器」，阅境也只会在本局图库保存副本。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("插件请求保存的图片预览")
                    } else if request.kind == .model {
                        Label("额外模型费用", systemImage: "lock.shield.fill")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("本次调用可能产生费用，模型响应将交给脚本。请核对目标和下方内容。拒绝后不会发送这次请求。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .regex {
                        let cardOnly = request.title == StoryTavernRegexHost.cardReviewTitle
                        Label(cardOnly ? "替换此角色规则" : "替换本局正则", systemImage: "checklist")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text(cardOnly
                             ? "请核对角色和保存前后的完整列表。未保留的角色规则会从本局副本删除，其他角色和本局共享规则不变。"
                             : "脚本申请修改本局正文和提示词处理规则。请核对完整列表，未列出的本局规则将被删除。全局、预设和角色卡规则保持不变。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .persona {
                        Label("保存到当前分支", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                    } else if request.kind == .transcript {
                        Label("修改当前分支的正式聊天记录", systemImage: "text.bubble")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("插件申请保存下方变更。请核对人物、消息和附加数据。保存后，这些内容可能参与后续生成。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .speakerBook {
                        Label("仅更改本局讲者使用的世界书", systemImage: "person.crop.circle")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("请核对目标讲者、书名和全部条目。原始角色卡、全局世界书和酒馆服务器保持不变。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .worldbookDeletion {
                        Label("删除本局整本世界书", systemImage: "trash")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("确认后会立即删除下列全部条目并解除这本书的聊天绑定。此操作无法撤销。其他分支、全局和角色世界书保持不变。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .worldbook {
                        Label("删除本局世界书条目", systemImage: "trash")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("请核对原文和版本。脚本随后保存这本书时才会删除该条目。此操作无法撤销，未绑定分组的最后一条被删除后，该分组也可能不再显示。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    } else if request.kind == .service {
                        Label("阅境连接确认", systemImage: "lock.shield.fill")
                            .font(.headline)
                            .foregroundStyle(appearance.sealAccent)
                        Text("这是本地插件发起的请求。请核对完整目标和发送内容。响应会交给脚本，拒绝不会影响本地阅读。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                    if !renderedPlainText.isEmpty {
                        Text(verbatim: renderedPlainText)
                            .font(.subheadline)
                            .textSelection(.enabled)
                            .foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .yuePaper(appearance, radius: 16)
                    }

                    if request.kind == .input {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("输入内容")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.secondary)
                            TextField("请输入…", text: $inputText, axis: .vertical)
                                .lineLimit(2...6)
                                .font(.subheadline)
                                .foregroundStyle(appearance.foreground)
                                .padding(12)
                                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                }
                        }
                    }
                }
                .padding(16)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        }
        .interactiveDismissDisabled(request.kind != .text)
        .onDisappear {
            if StoryHostPopupCenter.shared.activePopup?.id == request.id {
                StoryHostPopupCenter.shared.finishCurrent(accepted: false, input: nil)
            }
        }
    }
}

/// The message may describe a failure. Only use a progress indicator or a
/// neutral status icon, and keep long notices out of the WebView's way.
@MainActor
struct StoryHostPanelNotice: View {
    let message: String
    let appearance: LibraryAppearance
    let working: Bool
    @State private var expanded = false
    @ScaledMetric(relativeTo: .body) private var expandedHeight: CGFloat = 136

    init(message: String, appearance: LibraryAppearance, working: Bool = false) {
        self.message = message
        self.appearance = appearance
        self.working = working
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    if working {
                        ProgressView().tint(appearance.accent)
                    } else {
                        Image(systemName: "info.circle").foregroundStyle(appearance.accent)
                    }
                    Text(expanded ? "收起提示" : message)
                        .font(.footnote)
                        .foregroundStyle(appearance.foreground)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(appearance.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityHint(expanded ? "收起提示" : "展开完整提示")
            if expanded {
                ScrollView {
                    Text(verbatim: message)
                        .font(.subheadline).foregroundStyle(appearance.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: expandedHeight)
                .padding(.bottom, 10)
                .yueRevealTransition()
            }
        }
        .padding(.horizontal, 16)
        .background(appearance.surface)
        .yueMotion(value: expanded)
        .onChange(of: message) { _ in expanded = false }
    }
}

@MainActor
final class StoryPluginBundleSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = StoryTavernBundleMount.scheme
    // All imports on a page share the same immutable files, including late dynamic imports.
    var bundles: [String: StoryPluginBundleStorage.Bundle] = [:]
    private var pendingLibraries: [ObjectIdentifier: Task<Void, Never>] = [:]

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        if let url = urlSchemeTask.request.url,
           let file = StoryTavernFrameLibrary.name(for: url), urlSchemeTask.request.httpMethod == "GET" {
            let id = ObjectIdentifier(urlSchemeTask)
            pendingLibraries[id] = Task { @MainActor [weak self] in
                let data = await StoryTavernBuiltins.frameResource(file)
                guard !Task.isCancelled, let self, self.pendingLibraries.removeValue(forKey: id) != nil else { return }
                let mime = file.hasSuffix(".js") ? "application/javascript" : "text/css"
                guard let data, let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": mime + "; charset=utf-8", "Content-Length": String(data.count),
                                   "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store"]
                ) else {
                    urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            }
            return
        }
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == Self.scheme,
              url.host == "bundle" else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard comps.count >= 2,
              let bundle = bundles[comps[0]] else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        guard let relPath = StoryTavernBundleMount(bundle).path(for: url),
              let asset = StoryPluginBundleStorage.asset(in: bundle, path: relPath),
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": asset.mimeType,
                    "Content-Length": String(asset.data.count),
                    "Access-Control-Allow-Origin": "*",
                    "Cache-Control": "no-store"
                ]
              ) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(asset.data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        pendingLibraries.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }
}

/// Coordinates one warm, session-scoped ST-Host `WKWebView` per active story session so plugins
/// maintain live DOM/listeners/timers across turns, share state between background hooks and the
/// interactive extensions sheet, and support the credential-free virtual `/api/backends/...` bridge.
@MainActor
final class StoryPersistentWebHostPool {
    static let shared = StoryPersistentWebHostPool()

    private var hosts: [UUID: StoryPersistentWebHost] = [:]
    private var didRegisterBridge = false

    private init() {}

    func ensureBridgeRegistered() {
        guard !didRegisterBridge else { return }
        didRegisterBridge = true
        StoryVirtualGenerationBridge.shared.registerTurnExecutor { requestID, sessionID, configuration, body, generationType, nativeToolNames, requireDirectApproval, onPartial in
            try await StoryPersistentWebHostPool.shared.executeVirtualGeneration(
                requestID: requestID,
                sessionID: sessionID,
                configuration: configuration,
                body: body,
                generationType: generationType,
                nativeToolNames: nativeToolNames,
                requireDirectApproval: requireDirectApproval,
                onPartial: onPartial
            )
        }
    }

    func host(for sessionID: UUID) -> StoryPersistentWebHost {
        ensureBridgeRegistered()
        if let existing = hosts[sessionID] {
            return existing
        }
        // Keep only the active theater session host resident to avoid accumulating WKWebView memory.
        for (oldID, oldHost) in hosts where oldID != sessionID {
            oldHost.teardown()
        }
        hosts.removeAll()
        let created = StoryPersistentWebHost(sessionID: sessionID)
        hosts[sessionID] = created
        return created
    }

    func existingHost(for sessionID: UUID) -> StoryPersistentWebHost? {
        hosts[sessionID]
    }

    func release(sessionID: UUID) {
        StoryPresetSwitchCenter.shared.clear(sessionID: sessionID)
        StoryHostPopupCenter.shared.cancelSession(sessionID)
        StoryHostLiveBridgeState.shared.clearSession(sessionID)
        if let existing = hosts.removeValue(forKey: sessionID) {
            existing.teardown()
        }
    }

    func presetDidChange(sessionID: UUID, selected: String?) {
        let existing = hosts[sessionID]
        if let existing, !existing.isBound(to: selected) { release(sessionID: sessionID) }
        StoryHostLiveBridgeState.shared.retireManualPages(sessionID: sessionID)
    }

    /// Manual changes can arrive while an old page is prewarming. Cancel
    /// the owning host too, so a suspended load cannot recreate that page.
    func hearingDidChange(sessionID: UUID) {
        release(sessionID: sessionID)
        StoryHostLiveBridgeState.shared.retireManualPages(sessionID: sessionID)
        StoryLiveWKWebViewPool.shared.retireChatPages(sessionID: sessionID)
    }

    /// Stop timers, pending approvals and callbacks immediately on revocation,
    /// including when the theater is behind a settings sheet.
    func quickRepliesDidChange() {
        for id in Array(hosts.keys) where hosts[id]?.hasSharedQuickReplies == true {
            release(sessionID: id)
        }
    }

    func revokeLoadedScripts() {
        for id in Array(hosts.keys) { release(sessionID: id) }
    }

    func prepareGeneration(session: StorySession, requestID: UUID, usesHooks: Bool) {
        guard !Task.isCancelled else { return }
        let target = usesHooks ? host(for: session.id) : existingHost(for: session.id)
        target?.prepareGeneration(session: session, requestID: requestID, usesHooks: usesHooks)
    }

    func finishGeneration(sessionID: UUID, requestID: UUID) {
        existingHost(for: sessionID)?.finishGeneration(requestID: requestID)
    }

    func broadcastHostEvent(
        sessionID: UUID, eventName: String, payloadJSON: String? = nil,
        turns: [StoryTurn]? = nil, session: StorySession? = nil
    ) {
        var scope = existingHost(for: sessionID)?.projectedHearingScope
        if let turns, let session, session.id == sessionID {
            let messages = StoryTavernChatProjection.heardIncludingOpening(turns, session: session)
            scope = StoryTavernChatProjection.scopeKey(session: session, turns: messages)
            existingHost(for: sessionID)?.retireOtherSpeaker(session, turns: messages)
            let chat = StoryTavernChatProjection.json(turns: messages, name1: session.playerName, name2: session.characterName)
            existingHost(for: sessionID)?.synchronizeChat(turns: messages, chat: chat)
            StoryLiveWKWebViewPool.shared.synchronizeChat(sessionID: sessionID, chat: chat, hearingScope: scope)
        }
        var arguments: [Any] = []
        if let payloadJSON, let value = try? JSONSerialization.jsonObject(with: Data(payloadJSON.utf8), options: [.fragmentsAllowed]) {
            arguments.append(value)
        }
        relayInlineEvent(sessionID: sessionID, eventName: eventName, arguments: arguments, sender: nil, hearingScope: scope)
        if eventName == "message_sent" {
            relayInlineEvent(sessionID: sessionID, eventName: "user_message_rendered", arguments: arguments, sender: nil, hearingScope: scope)
        }
    }

    func relayInlineEvent(sessionID: UUID, eventName: String, arguments: [Any], sender: WKWebView?, hearingScope: String?) {
        StoryLiveWKWebViewPool.shared.deliver(sessionID: sessionID, eventName: eventName, arguments: arguments,
                                             hearingScope: hearingScope, excluding: sender)
        guard let host = existingHost(for: sessionID), host.projectedHearingScope == hearingScope else { return }
        host.emitCustomEvent(eventName: eventName, arguments: arguments)
    }

    func prewarmIfNeeded(session: StorySession, presetID: String?, service: LibraryService) async {
        let host = self.host(for: session.id)
        await host.prewarmIfNeeded(session: session, presetID: presetID, service: service)
    }

    private func executeVirtualGeneration(
        requestID: UUID,
        sessionID: UUID,
        configuration: StoryModelConfiguration,
        body: Data,
        generationType: StoryGenerationType,
        nativeToolNames: Set<String>,
        requireDirectApproval: Bool,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult? {
        guard let host = hosts[sessionID] else { return nil }
        return try await host.performVirtualGeneration(
            requestID: requestID,
            configuration: configuration,
            body: body,
            generationType: generationType,
            nativeToolNames: nativeToolNames,
            requireDirectApproval: requireDirectApproval,
            onPartial: onPartial
        )
    }
}

/// WebKit can export a remote accessibility tree even under hidden UIKit
/// ancestors. Keep the document alive and sized, but only put it in a
/// window when the player is actually using the original panel.
@MainActor
final class StoryHostPageMount: UIView {
    let document = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    override func layoutSubviews() {
        super.layoutSubviews()
        if document.frame != bounds { document.frame = bounds }
    }

    func showOriginal(_ requested: Bool) {
        if requested && !document.isHidden {
            guard document.superview == nil else { return }
            document.frame = bounds
            addSubview(document)
        } else if document.superview != nil {
            document.removeFromSuperview()
        }
    }
}

/// The theater owns the background document for its lifetime. Opening
/// another theater view must not pull a page out of a presented sheet.
@MainActor
struct StoryPersistentWebHostMountView: UIViewRepresentable {
    let sessionID: UUID

    func makeUIView(context: Context) -> StoryHostPageMount {
        let mount = StoryHostPageMount(frame: .zero)
        mount.isUserInteractionEnabled = false
        return mount
    }

    func updateUIView(_ uiView: StoryHostPageMount, context: Context) {
        let host = StoryPersistentWebHostPool.shared.host(for: sessionID)
        host.attachIfNotPresented(to: uiView.document)
    }
}

/// A successful first presentation does not make a later blank document ready.
/// Retired pages may resume after the existing post-reply hook has published
/// a committed page. A user's failed initial load always requires a new attempt.
struct StoryHostPanelState: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case loading, ready, unavailable, retired }
    enum Event: Sendable { case loaded(Bool), retired, resumed }

    private(set) var attempt = UUID()
    private(set) var phase = Phase.loading

    mutating func retry() {
        attempt = UUID()
        phase = .loading
    }

    mutating func receive(_ event: Event, attempt ticket: UUID) {
        guard ticket == attempt else { return }
        switch (phase, event) {
        case (.loading, .loaded(let success)): phase = success ? .ready : .unavailable
        case (.ready, .retired): phase = .retired
        case (.retired, .resumed): phase = .ready
        default: break
        }
    }
}

enum StoryPluginPanelSection: String {
    case settings, author, tools, buttons
}

/// Interactive view used inside `StoryUniversalExtensionsHostSheet` to inspect and interact with
/// the exact live persistent `WKWebView` running for the active story session.
@MainActor
struct StoryPersistentWebHostInteractiveSheet: View {
    let sessionID: UUID
    let service: LibraryService?
    let appearance: LibraryAppearance
    var settingsTarget: StoryPluginSettingsTarget? = nil
    var startInOriginal = false
    var initialSection: StoryPluginPanelSection = .settings
    var temporary = false
    @State private var original: Bool?
    @StateObject private var formModel = StoryPluginFormModel()
    private var native: Bool { settingsTarget != nil && !(original ?? startInOriginal) }
    @Environment(\.dismiss) private var dismiss
    @State private var panel = StoryHostPanelState()
    private var isBooting: Bool { panel.phase == .loading }
    private var ready: Bool { panel.phase == .ready }
    @State private var statusText: String?
    @StateObject private var files = StoryPluginFileExport()
    @State private var personaOffer: StoryHostPersonaOffer?
    @ObservedObject private var popupCenter = StoryHostPopupCenter.shared

    private func locate(_ section: StoryPluginPanelSection) {
        guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
              host.interactiveFiles === files else { return }
        host.revealPluginSettings(settingsTarget?.id, section: section)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if ready, let statusText, !statusText.isEmpty {
                    StoryHostPanelNotice(message: statusText, appearance: appearance)
                        .yueRevealTransition()
                }

                if settingsTarget != nil {
                    Picker("插件设置方式", selection: Binding<Bool>(
                        get: { !native }, set: { original = $0 }
                    )) {
                        Text("阅境设置").tag(false)
                        Text("原版面板").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .disabled(formModel.saving)
                    .accessibilityIdentifier("story.plugin.options.mode")
                }
                if !native {
                    if let service {
                        StoryPresetSwitchBar(sessionID: sessionID, service: service) { dismiss() }
                    }
                    StoryPluginFileExportBar(files: files)
                    StoryPluginTurnBar(sessionID: sessionID, appearance: appearance)
                }
                StoryPersistentWebHostInteractiveRepresentable(
                    sessionID: sessionID,
                    service: service,
                    files: files,
                    native: native,
                    originalPlugin: settingsTarget?.id,
                    initialSection: initialSection,
                    onStatus: { [ticket = panel.attempt] msg in
                        if ticket == panel.attempt { statusText = msg }
                    },
                    onDocument: { [ticket = panel.attempt] event in
                        guard ticket == panel.attempt else { return }
                        panel.receive(event, attempt: ticket)
                        if panel.phase == .retired { statusText = nil }
                    }
                )
                .id(panel.attempt)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!native)
                .accessibilityHidden(native)
                .overlay {
                    if isBooting {
                        ProgressView("正在载入本局扩展…")
                            .tint(appearance.accent)
                            .padding()
                            .yuePaper(appearance)
                    } else if !ready {
                        unavailablePanel.background(appearance.page).yueRevealTransition()
                    } else if native, let settingsTarget {
                        StoryNativePluginForm(
                            sessionID: sessionID, target: settingsTarget, files: files,
                            appearance: appearance, model: formModel, openOriginal: { original = true }
                        )
                    }
                }
                if ready && !native {
                    StoryHelperEnvironmentView(sessionID: sessionID, appearance: appearance, booting: isBooting)
                }
            }
            .background(appearance.page.ignoresSafeArea())
            .interactiveDismissDisabled(formModel.saving)
            .navigationTitle(settingsTarget?.title ?? "本局扩展面板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !native {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("身份") {
                            guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
                                  let offer = host.personaOffer(owner: files) else {
                                statusText = "请先在本局保存身份，等待扩展面板就绪并结束其他操作。"
                                return
                            }
                            personaOffer = offer
                        }
                        .disabled(!ready)
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            if settingsTarget != nil {
                                Button("作者入口") { locate(.author) }
                            }
                            Button("原版工具") { locate(.tools) }
                            Button("脚本按钮") { locate(.buttons) }
                            Button("插件设置") { locate(.settings) }
                        } label: {
                            Label("面板导航", systemImage: "list.bullet")
                        }
                        .disabled(!ready)
                        .accessibilityIdentifier("story.plugin.panel.sections")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(formModel.saving)
                        .accessibilityIdentifier("story.plugin.panel.done")
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
            .onDisappear {
                formModel.disconnect()
                files.cancel()
                if let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID), host.interactiveFiles === files {
                    host.reclaimToBackgroundIfNeeded(temporary: temporary)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { note in
                guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
                      host.interactiveFiles === files, let scene = note.object as? UIScene,
                      host.webView.window?.windowScene === scene else { return }
                files.workshop?.complete(false)
                host.cancelTranscript()
                StoryPluginTurnCenter.shared.requests[sessionID]?.cancel()
                host.cancelSpeakerBook()
                host.revokeSharedPersonas()
                personaOffer = nil
            }
            .sheet(item: Binding<StoryPluginWorkshopOffer?>(
                get: { files.workshop }, set: { _ in }
            )) { offer in
                AnyView(StoryPluginListView(service: service, appearance: appearance, sessionID: sessionID,
                                            workshopOffer: offer))
                    .onDisappear { offer.complete(false) }
            }
            .sheet(item: $personaOffer) { offer in
                StoryHostPersonaPicker(offer: offer) { selected in
                    guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID) else {
                        throw StoryPluginPersonaGrant.Failure.unavailable
                    }
                    try await host.sharePersonas(offer, selected: selected, owner: files)
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: Binding<StoryHostPopupRequest?>(
                get: {
                    guard let p = popupCenter.activePopup,
                          p.sessionID == sessionID,
                          p.presentWhenInteractive else { return nil }
                    return p
                },
                // The sheet resolves dismissal by request ID. A delayed nil setter
                // from the previous sheet must not reject the next queued request.
                set: { _ in }
            )) { req in
                StoryHostPopupModalSheet(request: req, appearance: appearance)
                    .presentationDetents([.medium, .large])
            }
        }
    }
    private var unavailablePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                YueSeal(systemImage: "puzzlepiece", appearance: appearance)
                YueSectionTitle(title: panel.phase == .retired ? "原扩展页面已关闭" : "面板暂时无法打开",
                                detail: statusText ?? "等本轮操作结束后，重新载入本局已启用的脚本。", appearance: appearance)
                Button {
                    statusText = nil
                    panel.retry()
                } label: {
                    Label("重新载入", systemImage: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .yuePaper(appearance, selected: true, radius: 14)
                }
                .buttonStyle(YuePressStyle())
                .accessibilityIdentifier("story.host.retry")
                if native { StoryUnconfirmedPluginDrafts(drafts: formModel.drafts) }
            }
            .padding(18)
            .yuePaper(appearance)
            .padding(16)
        }
    }
}

@MainActor
private struct StoryPersistentWebHostInteractiveRepresentable: UIViewRepresentable {
    let sessionID: UUID
    let service: LibraryService?
    let files: StoryPluginFileExport
    let native: Bool
    let originalPlugin: String?
    let initialSection: StoryPluginPanelSection
    let onStatus: (String) -> Void
    let onDocument: (StoryHostPanelState.Event) -> Void

    @MainActor
    final class Coordinator {
        var loading: Task<Void, Never>?
        var native = false
        var ready = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> StoryHostPageMount {
        let mount = StoryHostPageMount(frame: .zero)
        let container = mount.document
        // Never flash the previous speaker's page or an isolated preview
        // while the current chat and its visibility rules are being read.
        container.isHidden = true
        let host = StoryPersistentWebHostPool.shared.host(for: sessionID)
        let coordinator = context.coordinator
        coordinator.native = native
        if host.isInteractivePresented, host.interactiveFiles != nil, host.interactiveFiles !== files {
            coordinator.loading = Task { @MainActor in
                guard !Task.isCancelled else { return }
                onStatus("本局扩展面板已在其他窗口打开。关闭后再试。")
                onDocument(.loaded(false))
            }
            return mount
        }
        if host.interactiveFiles !== files { host.revokeSharedPersonas() }
        host.interactiveFiles = files
        host.isInteractivePresented = true
        host.interactiveNoticeHandler = onStatus
        host.interactiveDocumentHandler = nil
        host.attach(to: container, interactive: true, covered: native)
        coordinator.loading = Task { @MainActor [weak mount, weak coordinator] in
            guard let mount, !Task.isCancelled, host.interactiveFiles === files,
                  host.webView.superview === container else { return }
            let canPresent = await host.ensureBootstrappedForInteractiveSheet(service: service, owner: container)
            guard let coordinator, !Task.isCancelled, host.interactiveFiles === files, host.isInteractivePresented else { return }
            if canPresent, host.webView.superview === container {
                container.isHidden = false
                coordinator.ready = true
                mount.showOriginal(!coordinator.native)
                if !coordinator.native, originalPlugin != nil || initialSection != .settings {
                    host.revealPluginSettings(originalPlugin, section: initialSection)
                }
                host.interactiveDocumentHandler = { [weak mount, weak coordinator] event in
                    guard let mount, let coordinator else { return }
                    switch event {
                    case .retired: mount.document.isHidden = true
                    case .resumed: mount.document.isHidden = false
                    case .loaded: return
                    }
                    mount.showOriginal(!coordinator.native)
                    onDocument(event)
                }
            }
            onDocument(.loaded(canPresent && host.webView.superview === container))
        }
        return mount
    }

    func updateUIView(_ uiView: StoryHostPageMount, context: Context) {
        guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
              host.interactiveFiles === files, host.webView.superview === uiView.document else { return }
        // Opacity alone would keep foreground-only grants available to a covered page.
        let coordinator = context.coordinator
        let switched = coordinator.native != native
        coordinator.native = native
        uiView.document.accessibilityElementsHidden = native
        host.webView.isHidden = native
        uiView.showOriginal(!native)
        if switched, coordinator.ready {
            host.updateOriginalPanelVisibility()
            if !native, let originalPlugin { host.revealPluginSettings(originalPlugin) }
        }
    }

    static func dismantleUIView(_ uiView: StoryHostPageMount, coordinator: Coordinator) {
        uiView.showOriginal(false)
        coordinator.loading?.cancel()
        coordinator.loading = nil
    }
}

/// Saves accepted by one document. Operations use the store and may send a
/// WebKit receipt, but never enter acquireHost() or wait for a host phase.
/// The host can therefore drain the queue while it owns its presentation lock.
@MainActor
final class StoryTavernPageWrites {
    private(set) var tail: Task<Void, Never>?
    fileprivate var hasPendingWrites: Bool { !tasks.isEmpty }
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var lifetime = UUID()
    private var revision = UUID()

    func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let preceding = tail
        let id = UUID()
        revision = id
        let work = Task { @MainActor [weak self] in
            defer { self?.tasks.removeValue(forKey: id) }
            await preceding?.value
            guard !Task.isCancelled, self?.tasks[id] != nil else { return }
            await operation()
        }
        tasks[id] = work
        tail = work
    }

    /// The snapshot must include writes accepted during a suspended store
    /// read as well. Never retry the read against a replacement document.
    func readSettled<Value>(_ read: @MainActor () async -> Value?) async -> Value? {
        let source = lifetime
        while !Task.isCancelled && lifetime == source {
            let requested = revision
            await tail?.value
            guard !Task.isCancelled, lifetime == source else { return nil }
            if requested != revision { continue }
            let result = await read()
            guard !Task.isCancelled, lifetime == source else { return nil }
            if requested == revision { return result }
        }
        return nil
    }

    func cancelAll() {
        lifetime = UUID()
        for work in tasks.values { work.cancel() }
        tasks.removeAll()
        tail = nil
    }
}

@MainActor
final class StoryPersistentWebHost: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, StoryHostTurnConsumer {
    enum HookPhase {
        case chatChanged
        case preGeneration(StoryGenerationType, requestID: UUID)
        case postReply(replyText: String, sentUserMessage: Bool)

        var jsPhaseName: String {
            switch self {
            case .chatChanged: return "chat_changed"
            case .preGeneration: return "pre_generation"
            case .postReply: return "post_reply"
            }
        }

        var logPhase: StoryPluginExecutionEntry.Phase {
            switch self {
            case .chatChanged: return .chatChanged
            case .preGeneration: return .preGeneration
            case .postReply: return .postReply
            }
        }
    }

    struct PluginInput: Equatable, Sendable {
        let id: String
        let name: String
        let source: String
        let usesBrowserNetworkHook: Bool
        var installationID: UUID? = nil
        var helperScriptJSON: String? = nil
        // Provenance is assigned by the collector. IDs in a standalone
        // extension or a helper export are author-controlled.
        var isCardScript = false

        static func cardID(_ original: String, occupied: inout Set<String>) -> String {
            var key = "card-script::" + original
            while !occupied.insert(key).inserted { key = "card-script::" + key }
            return key
        }
    }

    private struct ActiveVirtualTurn {
        let onPartial: @Sendable (String) async -> Void
        let allowsTools: Bool
        let preprocessOutput: Bool
        var stream = StoryVirtualOutputStream()
        var previewTask: Task<Void, Never>?
        var validationTask: Task<Void, Never>?
        var lastPreview = ""
        var completing = false
        var parser: StoryModelSSEParser?
        var streamedContentType: String?
        var accumulatedRaw = ""
        let continuation: CheckedContinuation<StoryVirtualGenerationResult?, Error>
        var verifiedReply: StoryVirtualResponseParser.Outcome? = nil
        var formatOnly: Set<String> = []
        var continuationBody: Data?
    }

    private struct NetworkAttempt {
        let index: Int
        let startedAt = ProcessInfo.processInfo.systemUptime
        let comparison: StoryPluginNetworkReceipt.Comparison?
        var received = false
        var httpFailure = false
    }

    private struct VirtualRequestContext {
        let turnReqID: String
        let startedAt = ProcessInfo.processInfo.systemUptime
        var attemptCount = 0
        var attempts: [String: NetworkAttempt] = [:]
        let configuration: StoryModelConfiguration
        let originalBody: Data
        let processingPreset: StoryPresetVersion?
        let nativeToolNames: Set<String>
        let scriptToolNames: Set<String>
        let requireDirectApproval: Bool
        let trace: StoryRequestTrace?
        let history: StoryTavernWireHistory?
        var policies: [String: StoryTurnToolPolicy] = [:]
        var bodies: [String: Data] = [:]
        var lastUpstreamError: Error?
        var latestBackendRequestID: String?
        var deadline: Task<Void, Never>?
        var backendStreamTasks: [String: Task<Void, Never>] = [:]
    }

    let sessionID: UUID
    private(set) var webView: WKWebView
    var isInteractivePresented = false
    fileprivate weak var interactiveFiles: StoryPluginFileExport?
    var interactiveNoticeHandler: ((String) -> Void)?
    fileprivate var interactiveDocumentHandler: ((StoryHostPanelState.Event) -> Void)?

    private weak var backgroundContainer: UIView?
    private var presentationID = UUID()
    private var loadedFingerprint: String?
    private var loadedScriptRevision: Data?
    private let helperGzipPage = StoryHelperGzipPage()
    private var scriptRevision: Data? {
        // An absent historical snapshot means empty, never "load today's file".
        let data: Data?
        if let workspace { data = workspace.scriptData }
        else { data = StoryTavernScriptState.snapshot(sessionID: sessionID) }
        return data.map { Data(SHA256.hash(data: $0)) }
    }
    /// Retain the projection until the enclosing story transaction has actually
    /// committed. The virtual bridge can finish its last round before that point.
    @MainActor private final class HookProjection {
        let workspace: StoryTavernHookWorkspace
        private(set) var storageFailed = false
        var globals: [String: String] {
            get { workspace.globalVariables }
            set { workspace.globalVariables = newValue }
        }
        var storage: [String: Any]?
        var settings: [String: Any]?
        var customTasks: [(task: StoryPresetScheduledTask, scope: StoryCustomTaskScope, original: StoryPresetScheduledTask)] = []
        var proposedInput: String?
        var buttonNames: [String]?
        var inlineEvents: [(String, [Any])] = []
        var running = true
        var webWork: Bool?
        // Set only for a failure of the phase itself. An optional extension
        // reporting a warning does not invalidate unrelated processors.
        var phaseFailed = false
        var output: Bool?
        var tools: Set<String>?
        let master = StoryCustomScheduledTaskStore.isMasterEnabled()
        let toolMode = StoryTavernToolModeSettings.isEnabled()
        let virtual = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
        let external = StoryPluginBridgeSettings.allowsExternalNetwork()
        let installations = StoryDeclarativePluginSettings.installationIDs
        var settingsMatch: Bool {
            master == StoryCustomScheduledTaskStore.isMasterEnabled() &&
            toolMode == StoryTavernToolModeSettings.isEnabled() &&
            virtual == StoryPluginBridgeSettings.isVirtualFetchBridgeActive() &&
            external == StoryPluginBridgeSettings.allowsExternalNetwork() &&
            installations == StoryDeclarativePluginSettings.installationIDs
        }
        var needsReload = false
        private var checkpoint: StoryTavernHookWorkspace.WriteCheckpoint
        private(set) var issue: StoryRequestDiagnostic.ScriptIssue?
        // Page preferences and callbacks are not part of the story transaction.
        // Preserve the existing discard/reload policy for a failed document
        // even if the next, independent story phase can safely continue.
        private(set) var executionFailed = false

        init(_ workspace: StoryTavernHookWorkspace) {
            self.workspace = workspace
            checkpoint = workspace.writeCheckpoint
        }

        func note(_ failure: StoryRequestDiagnostic.ScriptIssue, required: Bool = false) {
            executionFailed = true
            if issue == nil || (required && !phaseFailed) { issue = failure }
            if required { phaseFailed = true }
        }

        // Call only after draining this phase. A failed observer that changed
        // nothing cannot veto the next processor. Incomplete writes, rejected
        // saves and failed required hooks still invalidate the entire turn.
        func finishPhase() -> Bool {
            let current = workspace.writeCheckpoint
            guard !phaseFailed, issue == nil || checkpoint == current else { return false }
            checkpoint = current
            issue = nil
            return true
        }

        func publishSettings(hearingScope: String?, page: inout StoryPluginWebStorageStore.Page) {
            guard workspace.committed else { return }
            guard !executionFailed else {
                storageFailed = storage != nil || settings != nil || !customTasks.isEmpty
                return
            }
            if workspace.needsGlobalRefresh { needsReload = true }
            guard !workspace.rewinding else { return }
            if let storage, !StoryTaskJSWebViewRepresentable.Coordinator.persistWebStorageFromJS(storage, page: &page) {
                storageFailed = true
            }
            if let settings, !StoryTaskJSWebViewRepresentable.Coordinator.persistExtensionSettingsFromJS(settings, page: &page) {
                storageFailed = true
            }
            if storageFailed { needsReload = true }
            for change in customTasks {
                guard StoryCustomScheduledTaskStore.load(scope: change.scope).contains(change.original) else {
                    needsReload = true
                    continue
                }
                StoryCustomScheduledTaskStore.upsert(change.task, scope: change.scope)
            }
            if let proposedInput { StoryHostLiveBridgeState.shared.compose(proposedInput, for: workspace.sessionID) }
            if let buttonNames { StoryHostLiveBridgeState.shared.updateButtons(buttonNames, for: workspace.sessionID) }
            for (name, arguments) in inlineEvents {
                StoryLiveWKWebViewPool.shared.deliver(sessionID: workspace.sessionID, eventName: name, arguments: arguments,
                                                     hearingScope: hearingScope)
            }
        }
    }
    private var preferencePage = StoryPluginWebStorageStore.Page()
    private var projection: HookProjection?
    private let scriptSources = StoryTavernBrowserRuntime.ScriptSources()

    private func reportStorageFailure() {
        invalidateConflictingSettings()
        let summary = StoryTavernBrowserRuntime.issue("storage")
        StoryPluginExecutionLogCenter.shared.record(.init(sessionID: sessionID,
            pluginID: "browser-preferences", pluginName: "插件设置",
            phase: .scriptButton, engine: .wkWebViewHost, status: .failed, detailSummary: summary))
        interactiveNoticeHandler?(summary)
    }
    private let metadataPage = StoryTavernMetadataPage()
    private let transcript = StoryPluginTranscriptHost()
    private var reviewingChatWrite = false
    private var personaEpoch = UUID()
    private var personaGrant: StoryPluginPersonaGrant?
    private var personaCall: (id: String, job: Task<Void, Never>)?
    private var personaReceiptPage: String?
    private let worldbookApprovals = StoryWorldbookApprovals()
    private var speakerBookCallID: String?
    private var workspace: StoryTavernHookWorkspace? { projection?.workspace }
    private var rewinding: Bool { workspace?.rewinding == true }
    private func checkHookWrites(_ stage: StoryRequestDiagnostic.Stage = .handoff) -> Bool {
        guard let projection else { return true }
        if !projection.finishPhase() {
            let code: StoryRequestDiagnostic.Code = projection.issue?.reason == .changed ? .workspaceChanged : .scriptFailure
            projection.workspace.requestTrace?.fail(stage, code, script: projection.issue)
            projection.workspace.cancel()
            refuseHookEdit([:], reason: "脚本未完成，本轮暂存改动未提交。请查看插件执行记录。", issue: projection.issue)
        }
        return !projection.workspace.isSealed
    }
    private var workingGlobals: [String: String] { projection?.globals ?? StoryGlobalVariablesStore.load() }
    private func upsertPrompts(_ items: [StoryHostPromptInjection]) {
        if let workspace { workspace.upsertPrompts(items) }
        else { StoryHostPromptInjectionStore.upsert(items, sessionID: sessionID) }
    }
    private func removePrompts(ids: [String]) {
        if let workspace { workspace.removePrompts(ids: ids, scope: projectedCardScope) }
        else if ids.isEmpty { StoryHostPromptInjectionStore.clear(sessionID: sessionID, scope: projectedCardScope) }
        else { StoryHostPromptInjectionStore.remove(ids: ids, sessionID: sessionID, scope: projectedCardScope) }
    }
    private var eligibility = StoryVirtualGenerationEligibility()
    private var inFlightBootTask: Task<Void, Never>?
    private var bootContinuation: CheckedContinuation<Void, Never>?
    private var pendingHookContinuation: CheckedContinuation<Bool, Never>?
    private var pendingPhaseID: String?
    private var hostBusy = false
    private struct CommandCall {
        let id: UUID
        let running: Bool
        let reply: CheckedContinuation<String, Error>
    }
    private var commandCall: CommandCall?
    private var presentedOriginalDocument: String?
    private weak var settingsObserver: StoryPluginFormModel?
    private var observedDocument: String?
    private var settingsCall: CommandCall?
    private var settingsRejected = false
    // A history-only or scriptless request also locks the command sheet,
    // even though it has no virtual-generation eligibility or workspace.
    private var commandGenerationID: UUID?
    private weak var helperEnvironment: StoryHelperEnvironmentProbe?
    private var hostWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var tornDown = false
    private var hasApprovedCardScripts = false

    // Serializes snapshot mutation across actor suspension points without blocking WebKit callbacks.
    private func acquireHost() async -> Bool {
        guard !tornDown, !Task.isCancelled else { return false }
        if !hostBusy { hostBusy = true; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                hostWaiters.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let index = self.hostWaiters.firstIndex(where: { $0.id == id }) else { return }
                self.hostWaiters.remove(at: index).continuation.resume(returning: false)
            }
        }
    }

    private func releaseHost() {
        if hostWaiters.isEmpty { hostBusy = false }
        else { hostWaiters.removeFirst().continuation.resume(returning: true) }
    }
    private var bootTimeout: Task<Void, Never>?
    private var hookTimeout: Task<Void, Never>?
    private var isPageLoaded = false
    private var pageID = UUID().uuidString
    private var bootNavigation: ObjectIdentifier?
    private var navigationDidNotStart = false
    private var pageOperations: [UUID: Task<Void, Never>] = [:]
    private var serviceOperations: [String: UUID] = [:]
    private var agentCallID: String?
    private var agentContinuation: StoryHostAgentRequest.Continuation?
    private let extensionPromptEdits = StoryExtensionPromptEdits()
    private var pendingNativeRequests: Set<UUID> = []
    private var startupErrors: [String: String] = [:]
    private var loadedLibraryIDs = Set<String>()
    private(set) var hasSharedQuickReplies = false
    private var setupTickets: [String: UUID] = [:]
    private var bootLifecycleTime: UInt64 = 0
    private var deferredLifecycleTime: UInt64 = 0
    private let pageWrites = StoryTavernPageWrites()
    private var pendingSave: Task<Void, Never>? { pageWrites.tail }
    var canSwitchPreset: Bool {
        !tornDown && !hostBusy && commandCall == nil && commandGenerationID == nil && workspace == nil &&
        eligibility.requestID == nil && activeVirtualRequestContext == nil && pendingNativeRequests.isEmpty &&
        !pageWrites.hasPendingWrites
    }
    // Boot also uses a hook-drain ID. It only has a deferred commit when
    // runHooks owns that drain, not during prewarm or panel initialization.
    private var collectingHookWrites = false
    private var commitImmediately: Bool { !collectingHookWrites || pendingPhaseID == nil }

    private func startPageOperation(
        nativeRequest: Bool = false, serviceCall: String? = nil,
        _ operation: @escaping @MainActor (StoryPersistentWebHost) async -> Void
    ) {
        let id = UUID()
        if let serviceCall {
            guard serviceOperations[serviceCall] == nil else { return }
            serviceOperations[serviceCall] = id
        }
        if nativeRequest { pendingNativeRequests.insert(id) }
        let expectedPage = pageID
        let expectedProjection = projection
        pageOperations[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.pageOperations.removeValue(forKey: id)
                self.pendingNativeRequests.remove(id)
                if let serviceCall, self.serviceOperations[serviceCall] == id {
                    self.serviceOperations.removeValue(forKey: serviceCall)
                    if self.agentCallID == serviceCall { self.agentCallID = nil }
                }
            }
            guard !self.tornDown, self.pageID == expectedPage, self.projection === expectedProjection,
                  !Task.isCancelled else { return }
            await operation(self)
        }
    }

    private func enqueueSave(_ operation: @escaping @MainActor () async -> Void) {
        let expectedPage = pageID
        let expectedProjection = projection
        pageWrites.enqueue { [weak self] in
            guard let self, !self.tornDown, self.pageID == expectedPage, self.projection === expectedProjection,
                  !Task.isCancelled else { return }
            await operation()
        }
    }

    private func invalidatePage() {
        if isInteractivePresented { interactiveDocumentHandler?(.retired) }
        revokeSharedPersonas(invalidating: true)
        personaReceiptPage = nil
        helperGzipPage.reset()
        transcript.cancel()
        speakerBookCallID = nil
        worldbookApprovals.discard()
        extensionPromptEdits.reset()
        interactiveFiles?.cancel()
        helperEnvironment?.pageRetired()
        helperEnvironment = nil
        if let commandCall {
            self.commandCall = nil
            commandCall.reply.resume(throwing: StoryPluginCommandIssue.changed)
        }
        if let settingsCall {
            self.settingsCall = nil
            settingsCall.reply.resume(throwing: StoryPluginCommandIssue.changed)
        }
        observedDocument = nil
        settingsRejected = false
        pageID = UUID().uuidString
        bootNavigation = nil
        for task in pageOperations.values { task.cancel() }
        pageOperations.removeAll()
        serviceOperations.removeAll()
        agentCallID = nil
        agentContinuation = nil
        pendingNativeRequests.removeAll()
        startupErrors.removeAll()
        loadedLibraryIDs.removeAll()
        setupTickets.removeAll()
        bootLifecycleTime = 0
        deferredLifecycleTime = 0
        pageWrites.cancelAll()
        for task in externalFetchTasks.values { task.cancel() }
        externalFetchTasks.removeAll()
        StoryHostPopupCenter.shared.cancelSession(sessionID)
    }

    private var externalAllowedOnBoot = StoryPluginBridgeSettings.allowsExternalNetwork()

    // Active turn/hook state mutated from JS bridge callbacks
    private var activeService: LibraryService?
    private var activePreset: StoryPresetVersion?
    private var projectedSpeaker: StorySession? {
        didSet { projectedCardScope = projectedSpeaker?.cardPromptScope }
    }
    private var projectedCardScope: String?
    fileprivate private(set) var projectedHearingScope: String?
    private var hasRealPreset = false
    private var allPresetsPayloadJSON = "[]"
    private var committedVariables: [String: String] = [:]
    private var activeVariables: [String: String] {
        get { workspace?.variables ?? committedVariables }
        set {
            if let workspace { workspace.variables = newValue }
            else { committedVariables = newValue }
        }
    }
    private var snapshotTurnsByID: [UUID: StoryTurn] = [:]
    private var editsSinceProjection: Set<UUID> = []
    private var pendingTurnEdits: [UUID: (action: String?, narration: String?)] = [:]
    private var persistedUpdatedTurns: [StoryTurn] = []
    private var didMutatePreset = false
    private var didMutateVariables = false
    private var pluginErrorsByID: [String: String] = [:]
    private var injectionCount = 0
    private var variableChangeCount = 0
    private var presetChangeCount = 0
    private var messageEditCount = 0
    private let schemeHandler = StoryPluginBundleSchemeHandler()
    private var documentAddress: String {
        StoryTavernBrowserRuntime.pageAddress(hasBundles: !schemeHandler.bundles.isEmpty)
    }

    // Virtual fetch & turn driver tracking
    private var activeVirtualRequestContext: VirtualRequestContext?
    private var activeVirtualTurns: [String: ActiveVirtualTurn] = [:]
    private var externalFetchTasks: [String: Task<Void, Never>] = [:]

    typealias Backend = @Sendable (
        StoryTavernWireAdapter, Bool, @escaping @Sendable (Int, String, String?) async -> Void,
        @escaping @Sendable (Data) async -> Void
    ) async throws -> Void
    private let sendBackend: Backend
    typealias DocumentLoader = @MainActor (WKWebView, String, URL?) -> WKNavigation?
    private let loadDocument: DocumentLoader

    init(sessionID: UUID,
         loadDocument: @escaping DocumentLoader = { $0.loadHTMLString($1, baseURL: $2) },
         sendBackend: @escaping Backend = { adapter, approval, headers, chunks in
        try await StoryModelTransport.streamTavernExchange(adapter, requireDirectApproval: approval,
                                                          onHTTPHeaders: headers, onChunk: chunks)
    }) {
        self.sessionID = sessionID
        self.loadDocument = loadDocument
        self.sendBackend = sendBackend
        webView = Self.makeWebView(handler: schemeHandler, ephemeral: false)
        super.init()
        connectWebView()
        StoryHostLiveBridgeState.shared.observe(self)
        metadataPage.observe { [weak self] updated in
            guard let self, !self.tornDown, self.sessionID == updated.sessionID, self.workspace == nil,
                  self.metadataPage.replace(updated), self.isPageLoaded else { return }
            self.runScriptIgnoringResult(self.metadataPage.script)
        }
    }

    private static func makeWebView(handler: StoryPluginBundleSchemeHandler, ephemeral: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = ephemeral ? .nonPersistent() : .default()
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(handler, forURLScheme: StoryPluginBundleSchemeHandler.scheme)
        let controller = WKUserContentController()
        config.userContentController = controller
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        return wv
    }

    private func connectWebView() {
        webView.configuration.userContentController.add(self, name: "xbTaskBridge")
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// A rewind has no access to the current page's cookies, IndexedDB,
    /// sessionStorage, outstanding JS timers or retained event listeners.
    private func replaceWebView(ephemeral: Bool) {
        interactiveFiles?.cancel()
        let container = webView.superview
        let covered = isInteractivePresented && webView.isHidden
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        webView.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
        webView = Self.makeWebView(handler: schemeHandler, ephemeral: ephemeral)
        connectWebView()
        if let container {
            attach(to: container, interactive: isInteractivePresented, covered: covered)
        } else {
            webView.isHidden = covered
        }
    }

    private func finishPageWaiters(error: Error) {
        let discardIsolatedPage = workspace != nil
        workspace?.requestTrace?.fail(.handoff, .pageChanged)
        workspace?.cancel()
        projection = nil
        metadataPage.replace(nil)
        schemeHandler.bundles.removeAll()
        loadedFingerprint = nil
        eligibility.invalidate()
        invalidatePage()
        inFlightBootTask?.cancel()
        inFlightBootTask = nil
        if let ctx = activeVirtualRequestContext {
            finishBackendStreams(turnReqID: ctx.turnReqID, abort: true)
        }
        isPageLoaded = false
        let turns = activeVirtualTurns
        activeVirtualTurns.removeAll()
        for turn in turns.values {
            turn.previewTask?.cancel()
            turn.validationTask?.cancel()
            turn.continuation.resume(throwing: error)
        }
        finishHook(timedOut: true)
        finishBoot()
        if discardIsolatedPage, !tornDown { replaceWebView(ephemeral: false) }
    }

    fileprivate func isBound(to presetID: String?) -> Bool {
        // An unfinished boot must never outlive an explicit selection.
        isPageLoaded && (hasRealPreset ? activePreset?.summary.id : nil) == presetID
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        StoryPluginTurnCenter.shared.requests[sessionID]?.cancel()
        StoryHostLiveBridgeState.shared.stopObserving(self)
        metadataPage.detach()
        for waiter in hostWaiters { waiter.continuation.resume(returning: false) }
        hostWaiters.removeAll()
        finishPageWaiters(error: CancellationError())
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        // A sheet may still retain the web view. Terminate the old document's timers.
        webView.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
        webView.removeFromSuperview()
    }

    func attach(to container: UIView, interactive: Bool, covered: Bool = false) {
        if !interactive {
            backgroundContainer = container
            container.isHidden = true
        } else {
            presentationID = UUID()
        }
        // The hosting layer manages the wrapper view. WebKit can expose its
        // own remote accessibility tree through it. Set the page's visibility
        // at every transfer, including a replacement document behind a form.
        container.accessibilityElementsHidden = !interactive || covered
        webView.isHidden = !interactive || covered
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(webView)
        }
        webView.isUserInteractionEnabled = interactive && workspace == nil
    }

    func attachIfNotPresented(to bgContainer: UIView) {
        backgroundContainer = bgContainer
        guard !isInteractivePresented else { return }
        if webView.superview !== bgContainer {
            attach(to: bgContainer, interactive: false)
        }
    }

    private func runScriptIgnoringResult(_ script: String) {
        webView.evaluateJavaScript(script + "\n; void 0;", completionHandler: nil)
    }

    @discardableResult
    func reclaimToBackgroundIfNeeded(temporary: Bool = false) -> Task<Void, Never>? {
        StoryPluginTurnCenter.shared.requests[sessionID]?.cancel()
        revokeSharedPersonas()
        cancelTranscript()
        cancelSpeakerBook()
        cancelStandaloneAgent()
        interactiveFiles?.cancel()
        interactiveFiles = nil
        settingsObserver = nil
        let usedOriginal = presentedOriginalDocument == pageID
        presentedOriginalDocument = nil
        webView.isHidden = false
        helperEnvironment?.cancel()
        if isPageLoaded {
            runScriptIgnoringResult("window.__yjRuntime?.stopSettings?.();window.__yjRuntime?.setPanelPresented?.(false);")
        }
        isInteractivePresented = false
        interactiveNoticeHandler = nil
        interactiveDocumentHandler = nil
        // A refused or superseded panel never displayed this document.
        // Dismissing it must not trigger a save inside another turn's preview.
        let flushOriginal = usedOriginal && !tornDown && isPageLoaded && webView.superview?.isHidden == false &&
            workspace == nil && eligibility.requestID == nil && commandGenerationID == nil
        let flush = "window.syncPresetEntriesToHost && window.syncPresetEntriesToHost();"
        if temporary && backgroundContainer == nil {
            let closing = presentationID
            return Task { @MainActor [weak self] in
                guard let self else { return }
                @MainActor func stillUnowned() -> Bool {
                    !self.tornDown && self.presentationID == closing && !self.isInteractivePresented &&
                        self.backgroundContainer == nil && self.workspace == nil && self.eligibility.requestID == nil &&
                        self.commandGenerationID == nil &&
                        StoryPersistentWebHostPool.shared.existingHost(for: self.sessionID) === self
                }
                guard stillUnowned() else { return }
                // Wait for the original panel's final storage messages and
                // accepted follow-up writes before tearing down its timers.
                if flushOriginal {
                    _ = try? await self.webView.evaluateJavaScript(flush + "void 0;")
                    guard stillUnowned() else { return }
                    await StoryTaskJSWebViewRepresentable.Coordinator.finishPreferences(in: self.webView)
                }
                let settled: Bool? = await self.pageWrites.readSettled { true }
                guard settled == true, stillUnowned() else { return }
                StoryPersistentWebHostPool.shared.release(sessionID: self.sessionID)
            }
        }
        if flushOriginal { runScriptIgnoringResult(flush) }
        if let bg = backgroundContainer {
            attach(to: bg, interactive: false)
        }
        return nil
    }

    @discardableResult
    func triggerScriptButton(name: String) -> Bool {
        guard isPageLoaded, loadedFingerprint != nil, !tornDown, workspace == nil else { return false }
        let lit = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name)
        let js = """
        (function(title){
          if (window.__stEventSource && window.__stEventSource.emit) {
            window.__stEventSource.emit('button:' + title);
            window.__stEventSource.emit('xb_script_btn_' + title);
          }
        })(\(lit));
        """
        runScriptIgnoringResult(js)
        return true
    }

    func receiveHostEdit(_ edit: StoryHostLiveBridgeState.Edit) {
        guard !tornDown, !rewinding, edit.sessionID == sessionID, let speaker = projectedSpeaker,
              snapshotTurnsByID[edit.original.id] == edit.original else { return }
        guard !speaker.heardTurn(edit.updated).isHearingProjection else {
            retireProjection()
            return
        }
        if workspace != nil { projection?.needsReload = true }
        editsSinceProjection.insert(edit.original.id)
        snapshotTurnsByID[edit.original.id] = edit.updated
        if isPageLoaded { runScriptIgnoringResult(edit.pageScript) }
    }

    func synchronizeChat(turns: [StoryTurn], chat: String) {
        guard isPageLoaded, !tornDown, workspace == nil, let speaker = projectedSpeaker else { return }
        snapshotTurnsByID = StoryTavernChatProjection.editableOriginals(turns, session: speaker)
        runScriptIgnoringResult("window.__yjReplaceChat && window.__yjReplaceChat(\(chat));")
    }

    func emitCustomEvent(eventName: String, arguments: [Any]) {
        guard isPageLoaded, workspace == nil else { return }
        let payload = StoryTavernBrowserRuntime.payload([eventName, arguments] as [Any])
        runScriptIgnoringResult("window.__yjReceiveHostEvent && window.__yjReceiveHostEvent(...\(payload));")
    }

    // MARK: - Lifecycle Hook Entry Points

    /// Invalidate the outgoing page before an await can let one of its timers
    /// read or write the incoming speaker's projection, even for a scriptless turn.
    fileprivate func retireOtherSpeaker(_ session: StorySession, turns: [StoryTurn]? = nil) {
        guard let old = projectedSpeaker, !tornDown else { return }
        let changed = turns.map { StoryTavernChatProjection.scopeKey(session: session, turns: $0) != projectedHearingScope } ?? false
        guard changed || old.speakerID != session.speakerID ||
              old.speakerCard?.sourceID != session.speakerCard?.sourceID ||
              old.profile?.cast?.activePersona?.id != session.profile?.cast?.activePersona?.id ||
              old.isNarratorGeneration != session.isNarratorGeneration ||
              old.playerName != session.playerName || old.characterName != session.characterName ||
              old.personaText != session.personaText ||
              projectedCardScope != session.cardPromptScope else { return }
        retireProjection()
    }

    private func retireProjection() {
        let retired = webView
        finishPageWaiters(error: CancellationError())
        projectedSpeaker = nil
        projectedHearingScope = nil
        activePreset = nil
        hasApprovedCardScripts = false
        snapshotTurnsByID.removeAll()
        pendingTurnEdits.removeAll()
        editsSinceProjection.removeAll()
        activeVariables.removeAll()
        StoryHostLiveBridgeState.shared.updateButtons([], for: sessionID)
        // Loading blank HTML in the old view would be rejected by our main
        // frame navigation policy outside boot. Detach that page completely.
        if webView === retired, !tornDown { replaceWebView(ephemeral: false) }
    }

    func prepareGeneration(session: StorySession, requestID: UUID, usesHooks: Bool) {
        guard !tornDown, session.id == sessionID else { return }
        // The theater announces the request before workspace creation. The
        // script runner must not retire that page when it sees the same ID.
        if usesHooks, commandGenerationID == requestID, eligibility.requestID == requestID { return }
        if personaReceiptPage == pageID { retireProjection() }
        revokeSharedPersonas()
        cancelTranscript()
        cancelSpeakerBook()
        cancelStandaloneAgent()
        interactiveFiles?.cancel()
        helperEnvironment?.pageRetired()
        // A command belongs to the committed page only. Do not let a pending
        // Promise or a late approval enter a preview, even for scriptless turns.
        cancelSettingsCall()
        if let commandCall { cancelCommandCall(commandCall.id) }
        if let previous = workspace?.requestID ?? eligibility.requestID, previous != requestID || !usesHooks {
            finishGeneration(requestID: previous)
        }
        commandGenerationID = requestID
        // A hooked request retires the previous speaker only after pending
        // writes finish in runHooks. An unhooked request never enters it.
        if !usesHooks { retireOtherSpeaker(session) }
        if !usesHooks, projectedSpeaker != nil {
            let selected = StoryPresetSelection.active(sessionPresetID: session.presetID)
            let matchesPreset = selected == (hasRealPreset ? activePreset?.summary.id : nil)
            if !matchesPreset || (Self.enabledPluginInputs(session: session).isEmpty &&
                !StoryTavernHostPlan.hasWork(preset: activePreset, sessionID: sessionID)) {
                retireProjection()
            }
        }
        if usesHooks, eligibility.requestID != requestID { eligibility.begin(requestID) }
    }

    func finishGeneration(requestID: UUID) {
        if commandGenerationID == requestID { commandGenerationID = nil }
        guard eligibility.requestID == requestID || workspace?.requestID == requestID else { return }
        eligibility.invalidate(requestID)
        if let context = activeVirtualRequestContext {
            abortVirtualTurn(context.turnReqID, error: CancellationError())
        }
        guard let projection, projection.workspace.requestID == requestID else { return }
        let completed = projection.workspace
        if completed.committed {
            projection.publishSettings(hearingScope: projectedHearingScope, page: &preferencePage)
            if projection.storageFailed {
                if projection.executionFailed {
                    let warning = StoryPluginExecutionEntry.uncommittedPreferences
                    StoryPluginExecutionLogCenter.shared.record(.init(sessionID: sessionID,
                        pluginID: "browser-preferences", pluginName: "插件设置", phase: .postReply,
                        engine: .wkWebViewHost, status: .failed, detailSummary: warning))
                    interactiveNoticeHandler?(warning)
                } else { reportStorageFailure() }
            }
            committedVariables = completed.variables
            if let updated = completed.committedMetadata {
                metadataPage.replace(updated)
                metadataPage.publish(updated)
            }
        }
        guard completed.committed, !completed.rewinding, !projection.needsReload, !projection.executionFailed,
              pendingNativeRequests.isEmpty, externalFetchTasks.isEmpty, !projection.running else {
            retireProjection()
            return
        }
        self.projection = nil
        runScriptIgnoringResult(metadataPage.script +
            "window.__yjRuntime?.completeHostGeneration?.('\(requestID.uuidString)');" +
            "window.__yjRuntime?.endGroupGeneration?.('\(requestID.uuidString)');")
        webView.isUserInteractionEnabled = isInteractivePresented
    }

    func runHooks(
        session: StorySession,
        preset: StoryPresetVersion?,
        turns requestedTurns: [StoryTurn],
        modelName: String?,
        service: LibraryService,
        phase: HookPhase,
        workspace requestedWorkspace: StoryTavernHookWorkspace? = nil
    ) async -> (preset: StoryPresetVersion?, updatedTurns: [StoryTurn]) {
        let trace = requestedWorkspace?.requestTrace
        trace?.step(.hostBoot)
        guard await acquireHost() else {
            trace?.fail(.hostBoot, .hostMissing)
            requestedWorkspace?.cancel()
            return (preset, [])
        }
        defer { releaseHost() }
        let preparingID: UUID?
        if case .preGeneration(_, let id) = phase {
            guard eligibility.preparing(id), workspace == nil else {
                trace?.fail(.beforeGeneration, workspace == nil ? .ticketExpired : .busy)
                requestedWorkspace?.cancel()
                return (preset, [])
            }
            if let requestedWorkspace {
                guard requestedWorkspace.sessionID == session.id, requestedWorkspace.requestID == id,
                      !requestedWorkspace.isSealed else { requestedWorkspace.cancel(); return (preset, []) }
            }
            preparingID = id
        } else {
            preparingID = nil
            guard requestedWorkspace == nil, workspace == nil, eligibility.requestID == nil else { return (preset, []) }
        }
        var didBind = false
        defer {
            // Cover early exits before the projection was even installed.
            if !didBind, let requestedWorkspace, requestedWorkspace.requiresBrowserProcessing {
                trace?.fail(.beforeGeneration, .hookMissing)
                requestedWorkspace.cancel()
            }
            if let requestedWorkspace, workspace === requestedWorkspace {
                projection?.running = false
                if !didBind {
                    requestedWorkspace.cancel()
                    retireProjection()
                }
            }
            if let preparingID, eligibility.preparing(preparingID) { eligibility.invalidate(preparingID) }
        }
        @MainActor func current() -> Bool {
            guard !Task.isCancelled, !tornDown, requestedWorkspace?.isSealed != true else { return false }
            if let preparingID { return eligibility.preparing(preparingID) }
            return eligibility.requestID == nil && workspace == nil
        }
        let outgoingPage = pageID
        while let save = pendingSave {
            await save.value
            guard current(), pageID == outgoingPage else { requestedWorkspace?.cancel(); return (preset, []) }
            if pendingSave == save { break }
        }
        guard current() else { requestedWorkspace?.cancel(); return (preset, []) }
        retireOtherSpeaker(session, turns: requestedTurns)
        if let preparingID, !eligibility.preparing(preparingID) { eligibility.begin(preparingID) }
        // The theater may have captured its input before prewarm finished. Only
        // reconcile edited IDs and never expand the requested history on reroll.
        let edits = editsSinceProjection
        editsSinceProjection.removeAll()
        let turns: [StoryTurn]
        if requestedWorkspace == nil,
           requestedTurns.contains(where: { edits.contains($0.id) && snapshotTurnsByID[$0.id] != $0 }),
           let latest = try? await service.store.storyTurns(sessionID: session.id) {
            let live = Dictionary(uniqueKeysWithValues: latest.filter { edits.contains($0.id) }.map { ($0.id, $0) })
            turns = session.heardTurns(requestedTurns.compactMap { edits.contains($0.id) ? live[$0.id] : $0 })
        } else {
            turns = session.heardTurns(requestedTurns)
        }
        guard current() else { return (preset, []) }
        hasApprovedCardScripts = session.speakerCard?.enabledHelperScripts.contains { !$0.content.isEmpty } == true
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks = masterEnabled ? StoryTavernHostPlan.entries(preset: preset, sessionID: session.id)
            .filter(\.autoRuns).map(\.task) : []
        let plugins = Self.enabledPluginInputs(session: session)
        if hookTasks.isEmpty && plugins.isEmpty && !(masterEnabled && preset?.hasBrowserProcessors == true) {
            if projectedSpeaker != nil { retireProjection() }
            return (preset, [])
        }

        let startedUptime = ProcessInfo.processInfo.systemUptime
        let basePreset = preset ?? Self.emptyPresetPlaceholder()
        let allowExt = StoryPluginBridgeSettings.allowsExternalNetwork()
        let hearing = StoryTavernChatProjection.scopeKey(session: session, turns: turns)
        let fingerprint = Self.makeFingerprint(
            session: session, preset: preset, hookTasks: hookTasks, plugins: plugins, allowExternalNet: allowExt,
            hearingScope: hearing
        )
        if let requestedWorkspace {
            projection = HookProjection(requestedWorkspace)
            webView.isUserInteractionEnabled = false
        }
        var stalePreferences = settingsRejected
        if isPageLoaded, loadedFingerprint == fingerprint {
            let baseline = preferencePage
            let upToDate = await Task.detached(priority: .userInitiated) { baseline.isCurrent() }.value
            guard current() else { return (preset, []) }
            stalePreferences = stalePreferences || !upToDate
        }
        if rewinding || stalePreferences || loadedFingerprint != fingerprint || loadedScriptRevision != scriptRevision ||
            (workspace != nil && (!pageOperations.isEmpty || !externalFetchTasks.isEmpty)) {
            // Do this before installing a different preset or task snapshot, or whenever
            // another console surface updated localStorage / extension_settings on disk.
            invalidatePage()
            if rewinding { replaceWebView(ephemeral: true) }
            settingsRejected = false
            loadedFingerprint = nil
            isPageLoaded = false
        }
        self.activeService = service
        self.activePreset = basePreset
        self.projectedSpeaker = session
        self.projectedHearingScope = hearing
        self.hasRealPreset = (preset != nil)
        self.snapshotTurnsByID = StoryTavernChatProjection.editableOriginals(turns, session: session)
        self.pendingTurnEdits = [:]
        self.persistedUpdatedTurns = []
        self.didMutatePreset = false
        self.didMutateVariables = false
        self.pluginErrorsByID = startupErrors
        self.injectionCount = 0
        self.variableChangeCount = 0
        self.presetChangeCount = 0
        self.messageEditCount = 0

        let vars: [String: String]
        if let workspace { vars = workspace.variables }
        else { vars = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:] }
        guard current() else { return (preset, []) }
        if isPageLoaded {
            await metadataPage.refresh(service: service, sessionID: session.id, workspace: workspace)
            guard current() else { return (preset, []) }
        }
        self.activeVariables = vars
        collectingHookWrites = true
        defer { collectingHookWrites = false }
        if rewinding { self.allPresetsPayloadJSON = "[]" }
        else { self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service) }
        guard current() else { return (preset, []) }

        if loadedFingerprint != fingerprint || !isPageLoaded || loadedScriptRevision != scriptRevision {
            guard !Task.isCancelled, !tornDown else { return (preset, []) }
            await ensureBooted(
                fingerprint: fingerprint,
                session: session,
                preset: basePreset,
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: vars,
                modelName: modelName,
                allowExternalNet: allowExt
            )
        }

        await pendingSave?.value
        guard current(), isPageLoaded, loadedFingerprint == fingerprint else {
            trace?.fail(.hostBoot, isPageLoaded ? .pageChanged : .initializationTimeout)
            return (preset, [])
        }
        guard checkHookWrites(.hostBoot) else { return (preset, []) }
        trace?.step(.beforeGeneration)
        let dispatchPage = pageID
        let phaseTurns = turns.map { snapshotTurnsByID[$0.id] ?? $0 }
        let timedOut = await dispatchPhaseEvent(
            phase: phase,
            preset: activePreset ?? basePreset,
            turns: phaseTurns,
            session: session,
            variables: activeVariables,
            name1: Self.resolvedUserName(session: session),
            name2: Self.resolvedCharName(session: session),
            modelName: modelName
        )

        collectingHookWrites = false
        // A pending variable write changes the same optimistic snapshot as a
        // narration edit. Finish it before committing the phase's text edits.
        await pendingSave?.value
        if timedOut { trace?.fail(.beforeGeneration, .eventTimeout) }
        if timedOut, !Task.isCancelled, !tornDown, !current() {
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: sessionID, pluginID: "persistent-host", pluginName: "常驻宿主",
                phase: phase.logPhase, engine: .wkWebViewHost, status: .timedOut,
                detailSummary: "前置脚本未完成，本轮网页处理资格已取消。"
            ))
        }
        guard current(), dispatchPage == pageID || timedOut, checkHookWrites(.beforeGeneration) else { return (preset, []) }

        if workspace == nil, didMutateVariables, dispatchPage == pageID {
            try? await service.importStoryVariables(
                StoryVariableSnapshot(sessionID: session.id, values: activeVariables)
            )
        }
        guard current() else { return (preset, []) }
        var finalPreset = activePreset
        if !rewinding, didMutatePreset, hasRealPreset, dispatchPage == pageID, let updated = finalPreset {
            if let saved = try? await service.editStoryPreset(updated, replacing: basePreset) {
                guard current(), dispatchPage == pageID else { return (preset, []) }
                finalPreset = saved
                activePreset = saved
            } else {
                finalPreset = try? await service.store.storyPreset(id: basePreset.summary.id)
                guard current(), dispatchPage == pageID else { return (preset, []) }
                activePreset = finalPreset
                interactiveNoticeHandler?("预设已被其他页面修改，本轮脚本改动未写入。")
            }
        }
        if !rewinding, !pendingTurnEdits.isEmpty {
            for (turnID, edit) in pendingTurnEdits {
                guard current(), dispatchPage == pageID, let snapshot = snapshotTurnsByID[turnID] else { continue }
                if let saved = try? await service.editStoryTurn(
                    sessionID: session.id,
                    turnID: turnID,
                    action: edit.action,
                    narration: edit.narration,
                    expected: snapshot
                ) {
                    persistedUpdatedTurns.append(saved)
                    StoryHostLiveBridgeState.shared.publish(sessionID: session.id, original: snapshot, updated: saved)
                }
            }
        }

        let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedUptime) * 1000)
        if plugins.count + hookTasks.count > 1, injectionCount > 0 || variableChangeCount > 0 || presetChangeCount > 0 || messageEditCount > 0 {
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: session.id, pluginID: "host-phase-total", pluginName: "宿主事件 · 阶段合计",
                phase: phase.logPhase, engine: .wkWebViewHost, status: timedOut ? .timedOut : .effective,
                durationMs: durationMs, promptInjectionsCount: injectionCount, variableUpdatesCount: variableChangeCount,
                presetChangesCount: presetChangeCount, messageEditsCount: messageEditCount
            ))
        }
        let attributable = plugins.count == 1 && hookTasks.isEmpty
        for plugin in plugins {
            let err = pluginErrorsByID[plugin.id]
            let hasEffects = attributable && (injectionCount > 0 || variableChangeCount > 0 || presetChangeCount > 0 || messageEditCount > 0)
            let status: StoryPluginExecutionEntry.Status
            let detail: String
            if let err, !err.isEmpty {
                status = .failed
                detail = err
            } else if timedOut {
                status = .timedOut
                detail = "常驻宿主等待脚本事件完成超时"
            } else if StoryTavernLibrary.isLibrary(plugin.id) {
                status = .noOp
                detail = loadedLibraryIDs.contains(plugin.id) ? "共享库已提供指定导出。其他扩展是否调用它需另行核对。"
                    : "未收到共享库的导出回执。"
            } else if hasEffects {
                status = .effective
                detail = "宿主事件已产生改动，网络请求另计。"
            } else if plugin.usesBrowserNetworkHook {
                status = StoryPluginBridgeSettings.isVirtualFetchBridgeActive() ? .noOp : .partialNetworkOnly
                detail = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                    ? "脚本声明了网络钩子，实际请求以共享链路回执为准。"
                    : "虚拟网络桥当前已暂停或被绕过"
            } else {
                status = .noOp
                detail = "常驻宿主已加载，本轮事件未产生变量或提示词变动"
            }
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: session.id,
                pluginID: plugin.id,
                pluginName: plugin.name,
                phase: phase.logPhase,
                engine: .wkWebViewHost,
                status: status,
                durationMs: durationMs,
                promptInjectionsCount: attributable ? injectionCount : 0,
                variableUpdatesCount: attributable ? variableChangeCount : 0,
                presetChangesCount: attributable ? presetChangeCount : 0,
                messageEditsCount: attributable ? messageEditCount : 0,
                detailSummary: detail
            ))
        }

        if case .preGeneration(let type, let id) = phase, current(), !timedOut,
           isPageLoaded, loadedFingerprint == fingerprint, loadedScriptRevision == scriptRevision {
            if let projection {
                guard projection.settingsMatch else {
                    trace?.fail(.beforeGeneration, .settingsChanged)
                    return (preset, [])
                }
                if projection.workspace.requiresBrowserProcessing && projection.webWork != true {
                    trace?.fail(.beforeGeneration, .hookMissing)
                    return (preset, [])
                }
            }
            if let projection, projection.webWork == true, projection.virtual {
                projection.workspace.requiresBrowserProcessing = true
            }
            eligibility.bind(id, generation: type, page: pageID)
            if let workspace = requestedWorkspace {
                let document = pageID
                workspace.setWorldInfoHandler { [weak self, weak workspace] json in
                    guard let self, let workspace else { throw StoryGenerationError.browserUnavailable }
                    try await self.activateWorldInfo(json, workspace: workspace, document: document)
                }
            }
            didBind = eligibility.rejection(id, generation: type, page: pageID) == nil
        } else if preparingID != nil, loadedScriptRevision != scriptRevision {
            trace?.fail(.beforeGeneration, .scriptChanged)
        }
        if preparingID == nil, current(), !timedOut, isInteractivePresented, dispatchPage == pageID,
           isPageLoaded, loadedFingerprint == fingerprint, loadedScriptRevision == scriptRevision {
            interactiveDocumentHandler?(.resumed)
        }
        return (hasRealPreset ? finalPreset : preset, persistedUpdatedTurns)
    }

    /// Called once after the native scan. Do not synthesize a second
    /// generation-start event or expose an empty activation to listeners.
    private func activateWorldInfo(_ json: String, workspace: StoryTavernHookWorkspace, document: String) async throws {
        try Task.checkCancellation()
        guard await acquireHost() else { throw CancellationError() }
        defer { releaseHost() }
        @MainActor func current() -> Bool {
            !Task.isCancelled && !tornDown && isPageLoaded && pageID == document &&
                eligibility.requestID == workspace.requestID && self.workspace === workspace &&
                !workspace.isSealed && loadedScriptRevision == scriptRevision
        }
        workspace.requestTrace?.step(.worldInfo)
        guard current(), let bound = projection, !bound.running, !bound.needsReload, bound.settingsMatch else {
            let cause: StoryRequestDiagnostic.Code
            if pageID != document || !isPageLoaded { cause = .pageChanged }
            else if loadedScriptRevision != scriptRevision { cause = .scriptChanged }
            else if projection?.settingsMatch == false { cause = .settingsChanged }
            else if projection?.running == true { cause = .busy }
            else { cause = .workspaceChanged }
            workspace.requestTrace?.fail(.worldInfo, cause)
            workspace.cancel()
            throw StoryGenerationError.browserUnavailable
        }
        bound.running = true
        defer { bound.running = false }
        let timedOut = await waitForHookDrain(timeoutNanoseconds: 4_500_000_000) { phase in
            let rows = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(json)
            self.runScriptIgnoringResult("window.__yjActivateWorldInfo(\(rows), \(phase));")
        }
        if !timedOut, current() { await pendingSave?.value }
        guard !timedOut, current(), !bound.needsReload, bound.settingsMatch, checkHookWrites(.worldInfo) else {
            let cause: StoryRequestDiagnostic.Code
            if timedOut { cause = .eventTimeout }
            else if !bound.settingsMatch { cause = .settingsChanged }
            else if scriptRevision != loadedScriptRevision { cause = .scriptChanged }
            else { cause = .workspaceChanged }
            workspace.requestTrace?.fail(.worldInfo, cause)
            workspace.cancel()
            try Task.checkCancellation()
            throw StoryGenerationError.browserUnavailable
        }
        // WORLD_INFO_ACTIVATED can legitimately register a handler. Capture
        // the final capabilities before the preview crosses to the sender.
        if bound.virtual, bound.webWork == true { workspace.requiresBrowserProcessing = true }
        if workspace.requiresBrowserProcessing, bound.webWork != true {
            workspace.requestTrace?.fail(.worldInfo, .hookMissing)
            workspace.cancel()
            throw StoryGenerationError.browserUnavailable
        }
    }

    /// Never add the outgoing placeholder to stored history, turn snapshots
    /// or task scheduling. JS receives just the projected user side.
    private func pendingUserJSON() -> String {
        guard let session = projectedSpeaker, let pending = workspace?.pendingUser else { return "[]" }
        return StoryTavernChatProjection.json(turns: [session.heardTurn(pending)], name1: session.playerName, name2: session.characterName)
    }

    private struct CommittedPage {
        let session: StorySession
        let preset: StoryPresetVersion?
        let turns: [StoryTurn]
        let variables: [String: String]
    }

    /// Read from the old, still-valid page's settled state. Retiring it first
    /// would cancel edits that had already passed its permission checks.
    private func readCommittedPage(
        service: LibraryService, supplied: StorySession? = nil, presetID: String? = nil
    ) async -> CommittedPage? {
        await pageWrites.readSettled {
            guard !self.tornDown, self.workspace == nil, self.eligibility.requestID == nil else { return nil }
            let session: StorySession
            let selected: String?
            if let supplied {
                session = supplied
                selected = presetID
            } else {
                guard let current = try? await service.store.storyCastSnapshot(self.sessionID) else { return nil }
                session = current
                selected = StoryPresetSelection.active(sessionPresetID: session.presetID)
            }
            var preset: StoryPresetVersion?
            if let selected { preset = try? await service.store.storyPreset(id: selected) }
            guard !Task.isCancelled, session.id == self.sessionID,
                  let raw = try? await service.store.storyTurns(sessionID: session.id),
                  let vars = try? await service.storyTavernVariables(sessionID: session.id) else { return nil }
            return CommittedPage(session: session, preset: preset, turns: session.heardTurns(raw), variables: vars)
        }
    }

    func prewarmIfNeeded(session: StorySession, presetID: String?, service: LibraryService) async {
        guard await acquireHost() else { return }
        defer { releaseHost() }
        guard !tornDown, !Task.isCancelled, workspace == nil, eligibility.requestID == nil else { return }
        guard let page = await readCommittedPage(service: service, supplied: session, presetID: presetID),
              !tornDown, !Task.isCancelled, workspace == nil, eligibility.requestID == nil,
              StoryPresetSelection.active(sessionPresetID: session.presetID) == presetID else { return }
        let preset = page.preset
        let turns = page.turns
        retireOtherSpeaker(session, turns: turns)
        let settings = HostSettings()
        let inputs = await Self.pageInputs(session, preset: preset, turns: turns, settings: settings)
        guard !tornDown, !Task.isCancelled, workspace == nil, eligibility.requestID == nil,
              settings == HostSettings(), StoryPresetSelection.active(sessionPresetID: session.presetID) == presetID else { return }
        let plugins = inputs.plugins, hookTasks = inputs.tasks
        guard !hookTasks.isEmpty || !plugins.isEmpty || (settings.master && preset?.hasBrowserProcessors == true) else {
            if isPageLoaded, StoryPersistentWebHostPool.shared.existingHost(for: sessionID) === self {
                StoryPersistentWebHostPool.shared.release(sessionID: sessionID)
            }
            return
        }
        let allowExt = settings.network, hearing = inputs.hearing, fp = inputs.fingerprint
        guard loadedFingerprint != fp || !isPageLoaded || loadedScriptRevision != scriptRevision ||
                (hasRealPreset ? activePreset : nil) != preset else { return }

        let vars = page.variables
        invalidatePage()
        loadedFingerprint = nil
        isPageLoaded = false
        self.activeService = service
        self.activeVariables = vars
        self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service)
        guard !tornDown, !Task.isCancelled, eligibility.requestID == nil else { return }
        self.activePreset = preset ?? Self.emptyPresetPlaceholder()
        self.hasRealPreset = (preset != nil)
        self.projectedHearingScope = hearing
        self.snapshotTurnsByID = StoryTavernChatProjection.editableOriginals(turns, session: session)
        await ensureBooted(
            fingerprint: fp,
            session: session,
            preset: self.activePreset ?? Self.emptyPresetPlaceholder(),
            hookTasks: hookTasks,
            plugins: plugins,
            turns: turns,
            variables: vars,
            modelName: (try? Self.boundModel(for: session))?.model,
            allowExternalNet: allowExt
        )
    }

    fileprivate func ensureBootstrappedForInteractiveSheet(service: LibraryService?, owner: UIView) async -> Bool {
        @MainActor func current() -> Bool {
            !tornDown && !Task.isCancelled && isInteractivePresented && webView.superview === owner
        }
        @MainActor func available() -> Bool {
            guard current() else { return false }
            guard workspace == nil, eligibility.requestID == nil, commandGenerationID == nil else {
                interactiveNoticeHandler?("生成或审阅期间暂不能打开扩展面板。请在本轮结束后重新载入。")
                return false
            }
            return true
        }
        @MainActor func unavailable() -> Bool {
            if current() { interactiveNoticeHandler?("未能载入当前对话的扩展面板，请重试。") }
            return false
        }
        guard available() else { return false }
        guard let service, await acquireHost() else { return unavailable() }
        defer { releaseHost() }
        guard available() else { return false }
        let retryBuiltins = await StoryTavernBuiltins.shouldReloadOnOpen(startupErrors: startupErrors)
        guard available() else { return false }
        let snapshot = await readCommittedPage(service: service)
        guard available() else { return false }
        guard let snapshot else { return unavailable() }
        let session = snapshot.session
        let preset = snapshot.preset
        let turns = snapshot.turns
        retireOtherSpeaker(session, turns: turns)
        self.activeService = service
        let settings = HostSettings()
        let inputs = await Self.pageInputs(session, preset: preset, turns: turns, settings: settings)
        guard available(), settings == HostSettings() else { return unavailable() }
        let plugins = inputs.plugins, hookTasks = inputs.tasks
        let allowExt = settings.network, hearing = inputs.hearing, fp = inputs.fingerprint
        var stalePreferences = settingsRejected
        if isPageLoaded, loadedFingerprint == fp {
            let baseline = preferencePage
            let upToDate = await Task.detached(priority: .userInitiated) { baseline.isCurrent() }.value
            guard available() else { return false }
            stalePreferences = stalePreferences || !upToDate
        }
        if retryBuiltins || stalePreferences || loadedFingerprint != fp || !isPageLoaded ||
            loadedScriptRevision != scriptRevision || (hasRealPreset ? activePreset : nil) != preset {
            let vars = snapshot.variables
            invalidatePage()
            loadedFingerprint = nil
            isPageLoaded = false
            self.activeVariables = vars
            self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service)
            guard available() else { return false }
            self.activePreset = preset ?? Self.emptyPresetPlaceholder()
            self.hasRealPreset = (preset != nil)
            self.projectedHearingScope = hearing
            self.snapshotTurnsByID = StoryTavernChatProjection.editableOriginals(turns, session: session)
            await ensureBooted(
                fingerprint: fp,
                session: session,
                preset: self.activePreset ?? Self.emptyPresetPlaceholder(),
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: vars,
                modelName: (try? Self.boundModel(for: session))?.model,
                allowExternalNet: allowExt
            )
        } else {
            let document = pageID
            // Publish the settled rows before suspending again. A newer
            // edit received during the metadata read must not be overwritten.
            let messages = StoryTavernChatProjection.heardIncludingOpening(turns, session: session)
            synchronizeChat(turns: messages, chat: StoryTavernChatProjection.json(
                turns: messages, name1: session.playerName, name2: session.characterName
            ))
            await metadataPage.refresh(service: service, sessionID: sessionID)
            guard available() else { return false }
            guard document == pageID else { return unavailable() }
            runScriptIgnoringResult(metadataPage.script)
        }
        guard available() else { return false }
        let mountedDocument = pageID
        let matches = await Self.installedScriptsMatch(plugins, session: session, settings: settings)
        guard available(), mountedDocument == pageID, isPageLoaded, loadedFingerprint == fp,
              projectedHearingScope == hearing, matches, settings == HostSettings() else { return unavailable() }
        // Warm-up may have failed before a sheet was listening. Only repeat
        // the app's fixed issue descriptions, never an exception or script.
        if let issue = startupErrors.values.sorted().first {
            interactiveNoticeHandler?("有 \(startupErrors.count) 个扩展启动异常。\(issue)")
        } else if plugins.isEmpty && hookTasks.isEmpty {
            interactiveNoticeHandler?("当前没有加载扩展脚本或自动任务。")
        }
        // A warm page can return from the hidden host without a navigation.
        // Only this presentation may finish a delayed character edit.
        updateOriginalPanelVisibility()
        return true
    }

    // MARK: - Virtual Generation (/api/backends/...)

    func performVirtualGeneration(
        requestID: UUID,
        configuration: StoryModelConfiguration,
        body: Data,
        generationType: StoryGenerationType,
        nativeToolNames: Set<String>,
        requireDirectApproval: Bool,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult? {
        guard await acquireHost() else { throw CancellationError() }
        defer { releaseHost() }
        try Task.checkCancellation()
        guard !tornDown else { throw CancellationError() }
        // A prewarm or an old character's page must not intercept another speaker's turn.
        let trace = StoryRequestTrace.current ?? workspace?.requestTrace
        trace?.step(.handoff, kind: configuration.runtime.protocolSettings.kind)
        func unavailable(_ code: StoryRequestDiagnostic.Code) -> StoryGenerationError {
            trace?.fail(.handoff, code)
            return .browserUnavailable
        }
        guard eligibility.claim(requestID, generation: generationType, page: pageID) else {
            // A missed claim on a prepared workspace is terminal. Another
            // request cannot obtain a replacement ticket via this path.
            if workspace?.requestID == requestID || commandGenerationID == requestID {
                throw unavailable(eligibility.rejection(requestID, generation: generationType, page: pageID) ?? .ticketExpired)
            }
            return nil
        }
        let bound = projection
        var awaitingTool = false
        defer {
            bound?.running = false
            eligibility.finishRound(requestID, awaitingTool: awaitingTool)
        }
        if let bound {
            guard bound.workspace.requestID == requestID, !bound.workspace.isSealed,
                  !bound.running, !bound.needsReload else { throw unavailable(bound.running ? .busy : .workspaceChanged) }
            guard bound.settingsMatch else { throw unavailable(.settingsChanged) }
            bound.running = true
        }
        let document = pageID
        let requiresProcessing = bound?.workspace.requiresBrowserProcessing == true || bound?.webWork == true ||
            (StoryCustomScheduledTaskStore.isMasterEnabled() &&
             activePreset?.needsBrowserProcessing(allowTools: StoryTavernToolModeSettings.isEnabled()) == true)
        guard loadedScriptRevision == scriptRevision else { throw unavailable(.scriptChanged) }
        guard StoryPluginBridgeSettings.isVirtualFetchBridgeActive(), isPageLoaded,
              hasApprovedCardScripts || !Self.enabledPluginInputs().isEmpty ||
                StoryTavernHostPlan.hasWork(preset: activePreset, sessionID: sessionID) else {
            if requiresProcessing { throw unavailable(isPageLoaded ? .hookMissing : .pageChanged) }
            return nil
        }

        let output = StoryTavernHostData.object(activePreset?.spresetJSON)["OutputPreprocessing"] as? [String: Any]
        let preprocess = StoryCustomScheduledTaskStore.isMasterEnabled() && output?["enabled"] as? Bool == true &&
            (output?["script"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false

        // Sample the live settings in the same WebKit round trip as the hook check.
        let hookedSource = try? await webView.evaluateJavaScript("""
            (() => {
              if (typeof window.fetch !== 'function' || (window.fetch === window.__stOrigFetch && !window.__yjRuntime?.hasRequestWork())) return null;
              const source = window.oai_settings?.chat_completion_source;
              return {source:typeof source === 'string' ? source : 'custom', tools:window.__yjRuntime.toolNames(),
                      output:window.__yjRuntime.hasOutputProcessor()};
            })()
            """)
        guard let hook = hookedSource as? [String: Any], let source = hook["source"] as? String else {
            if requiresProcessing { throw unavailable(isPageLoaded ? .hookMissing : .pageChanged) }
            return nil
        }
        guard hook["output"] as? Bool == preprocess, bound?.output.map({ $0 == preprocess }) != false
        else { throw unavailable(.outputChanged) }
        let scriptToolNames = Set(hook["tools"] as? [String] ?? [])
        guard bound?.tools.map({ $0 == scriptToolNames }) != false else { throw unavailable(.scriptChanged) }
        let pluginBody = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(
            body, generationType: generationType, chatCompletionSource: source
        )
        guard let bodyString = String(data: pluginBody, encoding: .utf8) else {
            if requiresProcessing { throw StoryModelTransportError.malformed }
            return nil
        }

        let refresh: String
        if let bound, let speaker = projectedSpeaker {
            let catalog = await StoryTavernBrowserRuntime.catalog(
                activeService, sessionID: sessionID, character: speaker.characterName, preset: activePreset,
                session: speaker, workspace: bound.workspace
            )
            try Task.checkCancellation()
            guard projection === bound, !bound.workspace.isSealed, !bound.needsReload else { throw unavailable(.workspaceChanged) }
            guard bound.settingsMatch else { throw unavailable(.settingsChanged) }
            metadataPage.replace(bound.workspace.metadata)
            let globals = StoryTavernBrowserRuntime.payload(bound.workspace.globalVariables)
            let metadata = StoryTavernBrowserRuntime.payload(metadataPage.projection)
            refresh = "const conflict = window.__yjUpdateProjection(\(StoryTavernBrowserRuntime.payload(bound.workspace.variables)), \(catalog), \(globals), \(metadata), \(pendingUserJSON())); if (conflict) return conflict;"
        } else {
            refresh = ""
        }
        try Task.checkCancellation()
        guard !tornDown, isPageLoaded, pageID == document, eligibility.requestID == requestID,
              projection === bound, workspace?.isSealed != true else { throw unavailable(.pageChanged) }
              guard loadedScriptRevision == scriptRevision else { throw unavailable(.scriptChanged) }
        guard activeVirtualRequestContext == nil else { throw StoryGenerationError.busy }
        let turnReqID = "vturn_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.activeVirtualRequestContext = VirtualRequestContext(
            turnReqID: turnReqID,
            configuration: configuration,
            originalBody: body,
            processingPreset: requiresProcessing ? activePreset : nil,
            nativeToolNames: nativeToolNames,
            scriptToolNames: scriptToolNames,
            requireDirectApproval: requireDirectApproval,
            trace: trace, history: StoryTavernWireHistory.current
        )
        var completed = false
        defer {
            finishBackendStreams(turnReqID: turnReqID, abort: !completed)
        }

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<StoryVirtualGenerationResult?, Error>) in
                self.activeVirtualTurns[turnReqID] = ActiveVirtualTurn(
                    onPartial: onPartial,
                    allowsTools: true,
                    preprocessOutput: preprocess,
                    parser: nil,
                    streamedContentType: nil,
                    accumulatedRaw: "",
                    continuation: cont
                )
                let timeout = max(10, configuration.runtime.totalTimeoutSeconds) + 5
                self.activeVirtualRequestContext?.deadline = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    self?.abortVirtualTurn(turnReqID, error: URLError(.timedOut))
                }
                let reqLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(turnReqID)
                let bodyLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(bodyString)
                let extraPromptsJSON: String = {
                    let prompts = bound?.workspace.requestExtensionPrompts ?? []
                    guard !prompts.isEmpty, let data = try? JSONEncoder().encode(prompts) else { return "[]" }
                    return String(decoding: data, as: UTF8.self)
                }()
                let extraPromptsLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(extraPromptsJSON)
                // WebKit must receive a primitive, not the async function's Promise.
                let js = """
                (() => {
                  if (typeof window.__stExecuteTurnFetch !== 'function') return false;
                  \(refresh)
                  void window.__stExecuteTurnFetch(\(reqLiteral), \(bodyLiteral), \(StoryTavernBrowserRuntime.payload(Array(nativeToolNames))), \(extraPromptsLiteral));
                  return true;
                })()
                """
                self.webView.evaluateJavaScript(js) { [weak self] value, error in
                    guard let self, self.activeVirtualRequestContext?.turnReqID == turnReqID,
                          self.pageID == document else { return }
                    if error != nil {
                        self.activeVirtualRequestContext?.trace?.fail(.handoff, .scriptFailure,
                                                                     script: .init(.handoff, source: .host))
                        self.abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
                    } else if let conflict = value as? String,
                              let operation = StoryRequestDiagnostic.ScriptIssue.Operation(rawValue: conflict) {
                        let issue = StoryRequestDiagnostic.ScriptIssue(operation, reason: .changed)
                        self.activeVirtualRequestContext?.trace?.fail(.handoff, .workspaceChanged, script: issue)
                        self.workspace?.cancel()
                        self.abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
                    } else if (value as? Bool) != true {
                        self.fallbackIfNotStarted(turnReqID)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.abortVirtualTurn(turnReqID, error: CancellationError())
            }
        }
        await pendingSave?.value
        try Task.checkCancellation()
        guard eligibility.requestID == requestID, pageID == document, projection === bound,
              checkHookWrites(.output) else { throw unavailable(.workspaceChanged) }
        completed = result != nil
        // The parent may send a tool continuation through this same host. A
        // different phase or a page reload revokes this single-use handoff.
        awaitingTool = result?.rawCalls.isEmpty == false && result?.disablesNativeToolLoop == false
        return result
    }

    private func fallbackIfNotStarted(_ turnReqID: String) {
        guard let ctx = activeVirtualRequestContext, ctx.turnReqID == turnReqID else { return }
        // Never replay a request that may already have reached the upstream service.
        guard ctx.processingPreset == nil, projection?.webWork != true else {
            ctx.trace?.fail(.handoff, .hookMissing)
            abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
            return
        }
        guard ctx.attemptCount == 0, activeVirtualTurns[turnReqID]?.preprocessOutput != true else {
            abortVirtualTurn(turnReqID, error: StoryModelTransportError.network)
            return
        }
        activeVirtualTurns.removeValue(forKey: turnReqID)?.continuation.resume(returning: nil)
    }

    private func abortVirtualTurn(_ turnReqID: String, error: Error) {
        guard let entry = activeVirtualTurns.removeValue(forKey: turnReqID) else { return }
        entry.previewTask?.cancel()
        entry.validationTask?.cancel()
        finishBackendStreams(turnReqID: turnReqID, abort: true)
        entry.continuation.resume(throwing: error)
    }

    // Only the shared bridge can attest to the final request. Transient routing IDs stay in memory.
    private func recordAttempt(_ attempt: NetworkAttempt, failed: Bool) {
        var stages: [StoryPluginNetworkReceipt.Stage] = [.hookDetected, .enteredBackendBridge]
        if let comparison = attempt.comparison {
            stages.append(comparison.bodyChanged ? .bodyModified : .bodyUnchanged)
        } else {
            stages.append(.fallbackOrFailed)
        }
        if attempt.received { stages.append(.responseReceived) }
        if failed && attempt.comparison != nil { stages.append(.fallbackOrFailed) }
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "virtual-fetch-bridge", pluginName: "共享网络链路",
            phase: .preGeneration, engine: .wkWebViewHost, status: failed ? .failed : .effective,
            durationMs: Int((ProcessInfo.processInfo.systemUptime - attempt.startedAt) * 1000),
            networkReceipt: .init(stages: stages, comparison: attempt.comparison, attempt: attempt.index)
        ))
    }

    private func finishAttempt(turnReqID: String, reqID: String, failed: Bool) {
        guard activeVirtualRequestContext?.turnReqID == turnReqID,
              let attempt = activeVirtualRequestContext?.attempts.removeValue(forKey: reqID) else { return }
        recordAttempt(attempt, failed: failed || attempt.httpFailure)
    }

    private func finishBackendStreams(turnReqID: String, abort: Bool) {
        guard let ctx = activeVirtualRequestContext, ctx.turnReqID == turnReqID else { return }
        activeVirtualRequestContext = nil
        ctx.deadline?.cancel()
        for task in ctx.backendStreamTasks.values { task.cancel() }
        for attempt in ctx.attempts.values { recordAttempt(attempt, failed: true) }
        var stages: [StoryPluginNetworkReceipt.Stage] = [.hookDetected]
        if ctx.attemptCount > 0 { stages.append(.enteredBackendBridge) }
        stages.append(abort ? .fallbackOrFailed : .responseParsed)
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "virtual-fetch-bridge", pluginName: "共享网络链路",
            phase: .preGeneration, engine: .wkWebViewHost, status: abort ? .failed : .effective,
            durationMs: Int((ProcessInfo.processInfo.systemUptime - ctx.startedAt) * 1000),
            networkReceipt: .init(stages: stages)
        ))
        if isPageLoaded && (abort || !ctx.backendStreamTasks.isEmpty) {
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(turnReqID)
            runScriptIgnoringResult("window.__stAbortAllVirtualFetches && window.__stAbortAllVirtualFetches(\(literal));")
            if abort && ctx.attemptCount > 0 {
                emitCustomEvent(eventName: "generation_stopped", arguments: [])
            }
        }
    }

    // MARK: - WKNavigationDelegate & Boot / Phase Dispatch

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload {
            guard let files = interactiveFiles, webView === self.webView else { return .cancel }
            let document = pageID
            return files.policy(for: action, in: webView, packagePage: !schemeHandler.bundles.isEmpty) { [weak self, weak files, weak webView] in
                guard let self, let files, let webView else { return false }
                return !self.tornDown && self.isPageLoaded && self.pageID == document
                    && self.webView === webView && self.isInteractivePresented && self.interactiveFiles === files
                    && self.workspace == nil && self.commandGenerationID == nil && self.eligibility.requestID == nil
                    && !webView.isHidden && webView.superview?.isHidden == false && webView.isUserInteractionEnabled
                    && webView.window?.windowScene?.activationState == .foregroundActive
                    && StoryPersistentWebHostPool.shared.existingHost(for: self.sessionID) === self
            }
        }
        guard let target = action.targetFrame, webView === self.webView, !tornDown else { return .cancel }
        if !target.isMainFrame {
            return StoryTavernBrowserRuntime.permitsChildNavigation(
                to: action.request.url, externalOnBoot: externalAllowedOnBoot
            ) ? .allow : .cancel
        }
        guard action.navigationType == .other, bootContinuation != nil,
              let url = action.request.url, ["about:blank", documentAddress].contains(url.absoluteString)
        else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        guard webView === self.webView, let files = interactiveFiles, !tornDown else {
            download.cancel { _ in }
            return
        }
        files.adopt(download, from: navigationAction, in: webView)
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let terminated = ObjectIdentifier(webView)
        Task { @MainActor [weak self] in
            guard let self, ObjectIdentifier(self.webView) == terminated else { return }
            self.isPageLoaded = false
            self.finishPageWaiters(error: StoryModelTransportError.network)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                             withError error: Error) {
        guard let navigation else { return }
        let token = ObjectIdentifier(navigation), viewID = ObjectIdentifier(webView)
        let cancelled = (error as? URLError)?.code == .cancelled
        Task { @MainActor [weak self] in
            guard let self, ObjectIdentifier(self.webView) == viewID, self.bootContinuation != nil,
                  self.bootNavigation == token else { return }
            self.navigationDidNotStart = !cancelled
            self.finishBoot()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation else { return }
        let fingerprint = ObjectIdentifier(navigation), viewID = ObjectIdentifier(webView)
        Task { @MainActor [weak self] in
            guard let self, ObjectIdentifier(self.webView) == viewID, self.bootContinuation != nil,
                  self.bootNavigation == fingerprint else { return }
            self.isPageLoaded = true
            self.finishBoot()
        }
    }

    private func finishBoot() {
        bootTimeout?.cancel()
        bootTimeout = nil
        let pending = bootContinuation
        bootContinuation = nil
        pending?.resume()
    }

    private func ensureBooted(
        fingerprint: String,
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) async {
        while let running = inFlightBootTask {
            await running.value
            if inFlightBootTask == running { inFlightBootTask = nil }
        }
        guard !tornDown, !Task.isCancelled, activeVirtualRequestContext == nil,
              loadedFingerprint != fingerprint || !isPageLoaded || loadedScriptRevision != scriptRevision else { return }
        hasApprovedCardScripts = plugins.contains { $0.isCardScript }
        self.externalAllowedOnBoot = allowExternalNet
        let bootTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.activeVirtualRequestContext == nil else { return }
            await self.reloadHostHTML(
                session: session,
                preset: preset,
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: variables,
                modelName: modelName,
                allowExternalNet: allowExternalNet
            )
            guard !Task.isCancelled, self.isPageLoaded else { return }
            self.loadedFingerprint = fingerprint
        }
        inFlightBootTask = bootTask
        await bootTask.value
        if inFlightBootTask == bootTask {
            inFlightBootTask = nil
        }
    }

    private func reloadHostHTML(
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) async {
        await pendingSave?.value
        guard !Task.isCancelled, !tornDown else { return }
        invalidatePage()
        pluginErrorsByID.removeAll()
        isPageLoaded = false
        eligibility.discardDocument()
        let document = pageID
        loadedScriptRevision = scriptRevision
        projectedSpeaker = session
        let access = StoryCardExtensionAccess(session: session)
        let catalogPayload = await StoryTavernBrowserRuntime.catalog(
            activeService, sessionID: sessionID, character: session.characterName, preset: preset, session: session,
            workspace: workspace, cardAccess: access
        )
        guard !Task.isCancelled, !tornDown else { return }
        await StoryTavernBuiltins.prepare()
        await metadataPage.refresh(service: activeService, sessionID: sessionID, workspace: workspace)
        let settings = HostSettings()
        guard !Task.isCancelled, !tornDown, document == pageID,
              let boot = await Self.bootPreferences(plugins, session: session, settings: settings),
              !Task.isCancelled, !tornDown, document == pageID,
              access == StoryCardExtensionAccess(session: session),
              settings == HostSettings(), settings.network == allowExternalNet else { return }
        preferencePage = boot.page
        scriptSources.plugins = plugins.map { ($0.id, $0.isCardScript) }
        let html = makePersistentHostHTML(
            catalogPayload: catalogPayload,
            initialButtonsPayload: boot.buttons,
            session: session,
            preset: preset,
            hookTasks: hookTasks,
            plugins: plugins,
            turns: turns,
            variables: variables,
            modelName: modelName,
            allowExternalNet: allowExternalNet
        )
        await navigateHost(html)
        if navigationDidNotStart, !Task.isCancelled, !tornDown, pageID == document,
           let projection, let trace = projection.workspace.requestTrace,
           !projection.workspace.isSealed, !projection.needsReload, !projection.executionFailed,
           pendingNativeRequests.isEmpty, externalFetchTasks.isEmpty, activeVirtualRequestContext == nil {
            // Only WebKit's provisional failure (or no navigation object)
            // proves that the new document could not have run a script.
            let id = projection.workspace.requestID
            let unchanged = projection.settingsMatch && loadedScriptRevision == scriptRevision &&
                commandGenerationID == id && trace.evidence().code == .finished
            if eligibility.recoverProvisionalNavigation(id, neverCommitted: navigationDidNotStart,
                                                       unchanged: unchanged, delivery: trace.evidence().delivery) {
                replaceWebView(ephemeral: rewinding)
                await navigateHost(html)
            }
            if !isPageLoaded { trace.fail(.hostBoot, unchanged ? .navigationFailed : .settingsChanged) }
        }
        guard !Task.isCancelled, isPageLoaded else { return }
        // Navigation completion alone says nothing about APP_READY. Allow
        // the same event budget as the rest of the host, plus lifecycle work.
        let bootFailed = await waitForHookDrain(timeoutNanoseconds: 4_500_000_000 + bootLifecycleTime) { phaseLiteral in
            let js = self.metadataPage.script + "window.__stBootPluginsOnce && window.__stBootPluginsOnce(\(phaseLiteral));"
            self.runScriptIgnoringResult(js)
        }
        if bootFailed { workspace?.requestTrace?.fail(.hostBoot, .initializationTimeout) }
        if !collectingHookWrites { await pendingSave?.value }
    }

    private func navigateHost(_ html: String) async {
        // Recovery creates a different userContentController. Install the prepared
        // document-start scripts on the controller that will actually navigate.
        if StoryTavernBuiltins.install(into: webView.configuration.userContentController) {
            startupErrors.removeValue(forKey: StoryTavernBuiltins.startupIssue)
        } else {
            startupErrors[StoryTavernBuiltins.startupIssue] = StoryTavernBuiltins.unavailable
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.finishBoot()
            self.navigationDidNotStart = false
            self.bootNavigation = nil
            self.bootContinuation = cont
            if let navigation = self.loadDocument(self.webView, html, URL(string: self.documentAddress)) {
                self.bootNavigation = ObjectIdentifier(navigation)
            } else {
                self.navigationDidNotStart = true
                self.finishBoot()
                return
            }
            self.bootTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.bootContinuation != nil else { return }
                self.isPageLoaded = false
                self.finishBoot()
            }
        }
    }

    private func dispatchPhaseEvent(
        phase: HookPhase,
        preset: StoryPresetVersion,
        turns: [StoryTurn],
        session: StorySession,
        variables: [String: String],
        name1: String,
        name2: String,
        modelName: String?
    ) async -> Bool {
        let externalLittleWhiteBoxActive = StoryTavernEcosystem.hasExternalLittleWhiteBox(
            in: StoryDeclarativePluginSettings.enabledPlugins()
        )
        let due = externalLittleWhiteBoxActive ? [] : StoryTavernHostPlan.entries(preset: preset, sessionID: sessionID).compactMap { entry -> [String: String]? in
            guard StoryCustomScheduledTaskStore.isMasterEnabled(), entry.autoRuns,
                  entry.task.isDue(after: turns) else { return nil }
            return ["id": entry.task.id, "scope": entry.scope]
        }
        var statePayload: [String: Any] = [
            "phase": phase.jsPhaseName, "due": due, "turnID": turns.last?.id.uuidString ?? "", "chatID": sessionID.uuidString,
            "generationType": {
                if case .preGeneration(let type, _) = phase { return type.rawValue }
                return StoryGenerationType.normal.rawValue
            }(),
            "replyText": {
                if case .postReply(let txt, _) = phase {
                    if let last = turns.last, !last.isSystem {
                        return last.isHearingProjection ? last.assistantText ?? "" : txt
                    }
                }
                return ""
            }(),
            "sentUserMessage": {
                if case .postReply(_, let sent) = phase { return sent }
                return false
            }(),
            "presetName": preset.summary.name,
            "name1": name1,
            "name2": name2,
            "variables": variables,
            "globalVariables": workingGlobals,
            "metadata": metadataPage.projection,
            "personaDescription": session.personaText,
            "allPresetsJSON": allPresetsPayloadJSON,
            "chatJSON": StoryTaskJSWebViewRepresentable.Coordinator.serializeChatForJS(
                turns: StoryTavernChatProjection.heardIncludingOpening(turns, session: session), name1: name1, name2: name2
            ),
            "oaiJSON": settingsForPage(preset, session: session, modelName: modelName)
        ]
        // The page exposes a group only for a projected speaker with at
        // least one other on-stage member. A solo task, quiet prompt and
        // player impersonation do not start a group generation.
        if let speaker = session.speakerID, (session.profile?.cast?.presentMembers.count ?? 0) > 1 {
            if case .preGeneration(let type, let requestID) = phase, type != .impersonate, type != .quiet,
               workspace?.requestID == requestID {
                statePayload["groupGenerationID"] = requestID.uuidString
            } else if case .postReply = phase, let last = turns.last, !last.isSystem, last.speakerID == speaker {
                statePayload["groupReply"] = true
            }
        }
        if let workspace {
            statePayload["generationID"] = workspace.requestID.uuidString
            statePayload["pendingUserJSON"] = pendingUserJSON()
            statePayload["sendsUserEvent"] = workspace.sendsUserEvent
            statePayload["catalogJSON"] = await StoryTavernBrowserRuntime.catalog(
                activeService, sessionID: sessionID, character: session.characterName, preset: preset, session: session,
                workspace: workspace
            )
            guard self.workspace === workspace, !workspace.isSealed else { return true }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: statePayload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            workspace?.cancel()
            return true
        }
        let setupTime = workspace == nil ? deferredLifecycleTime : 0
        if workspace == nil { deferredLifecycleTime = 0 }
        return await waitForHookDrain(timeoutNanoseconds: 4_500_000_000 + setupTime) { phaseLiteral in
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(jsonStr)
            let js = "window.__stDispatchHostPhase && window.__stDispatchHostPhase(\(literal), \(phaseLiteral));"
            self.runScriptIgnoringResult(js)
        }
    }

    @discardableResult
    private func waitForHookDrain(timeoutNanoseconds: UInt64, trigger: (String) -> Void) async -> Bool {
        guard isPageLoaded, !Task.isCancelled, !tornDown else { return true }
        let phaseID = UUID().uuidString
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                self.pendingPhaseID = phaseID
                self.pendingHookContinuation = cont
                self.hookTimeout = Task { @MainActor [weak self] in
                    // The WebKit watchdog covers a stalled listener. A user-authorized
                    // model or service request has its own transport timeout and cancellation.
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        guard !Task.isCancelled, let self, self.pendingPhaseID == phaseID else { return }
                        guard self.pendingNativeRequests.isEmpty else { continue }
                        self.finishHook(timedOut: true)
                        return
                    }
                }
                trigger(StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(phaseID))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.pendingPhaseID == phaseID else { return }
                self.finishHook(timedOut: true)
            }
        }
    }

    private func finishHook(timedOut: Bool) {
        pendingPhaseID = nil
        hookTimeout?.cancel()
        hookTimeout = nil
        let pending = pendingHookContinuation
        pendingHookContinuation = nil
        if timedOut, pending != nil, isPageLoaded {
            invalidatePage()
            isPageLoaded = false
            eligibility.invalidate()
            loadedFingerprint = nil
        }
        pending?.resume(returning: timedOut)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === webView, !tornDown else { return }
        handleBridgeMessage(message.body)
    }

    private func refuseHookEdit(_ dict: [String: Any], reason: String, issue: StoryRequestDiagnostic.ScriptIssue? = nil) {
        interactiveNoticeHandler?(reason)
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "persistent-host", pluginName: "常驻宿主",
            phase: .preGeneration, engine: .wkWebViewHost, status: .failed, detailSummary: reason, scriptIssue: issue
        ))
        if let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") {
            startPageOperation { host in
                await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: reason)
            }
        }
    }

    /// A delayed callback on a reused page belongs to its own phase
    /// or stream. Reject it before the paused-workspace write check.
    /// Actual edit requests still go through the workspace policy.
    static func acceptsCallback(_ type: String, fields: [String: Any],
                                phase: String?, turn: String?) -> Bool {
        switch type {
        case "scriptError", "hookDone":
            return phase != nil && fields["phaseID"] as? String == phase
        case "requestEventBoundary", "virtualBackendFetch", "virtualTurnNotHooked", "virtualTurnChunk", "virtualTurnDone",
             "virtualTurnError", "processedPartial", "processedReply":
            return turn != nil && fields["turnReqId"] as? String == turn
        default:
            return true
        }
    }

    private func handleBridgeMessage(_ rawBody: Any) {
        guard let dict = rawBody as? [String: Any], dict["pageID"] as? String == pageID,
              let type = dict["type"] as? String else { return }
        guard Self.acceptsCallback(type, fields: dict, phase: pendingPhaseID,
                                   turn: activeVirtualRequestContext?.turnReqID) else {
            if type == "virtualBackendFetch", let id = dict["reqId"] as? String {
                sendJSStreamError(reqID: id, message: "No active story generation context.")
            }
            return
        }
        if personaReceiptPage == pageID {
            if type == "syncExtensionSettings" {
                StoryTaskJSWebViewRepresentable.Coordinator.replyToSettingsSave(dict, in: webView, saved: false)
            }
            return
        }
        if type == "pluginSettingsChanged" {
            if workspace == nil, isInteractivePresented, !settingsRejected { settingsObserver?.refresh() }
            return
        }
        if type == "syncExtensionSettings" {
            typealias Coordinator = StoryTaskJSWebViewRepresentable.Coordinator
            let paused = projection.map { !$0.running || $0.workspace.isSealed || rewinding } ?? false
            guard !settingsRejected, !paused,
                  let values = Coordinator.extensionSettingsRequest(dict, page: preferencePage, staged: projection?.settings) else {
                Coordinator.replyToSettingsSave(dict, in: webView, saved: false)
                return
            }
            if let projection {
                projection.settings = values
                Coordinator.replyToSettingsSave(dict, in: webView, saved: false, pending: true)
            } else {
                let saved = Coordinator.persistExtensionSettingsFromJS(values, page: &preferencePage)
                Coordinator.replyToSettingsSave(dict, in: webView, saved: saved)
                if !saved { reportStorageFailure() }
            }
            return
        }
        if settingsRejected && type == "syncWebStorage" { return }

        if let projection {
            if !projection.running || projection.workspace.isSealed {
                switch type {
                case "hookDone", "abortServiceFetch", "virtualBackendAbort": break
                case "syncWebStorage", "syncPresetEntries", "eventReceipt", "inlineEvent",
                     "runtimeIssue", "helperProbe", "libraryLoaded", "refreshIframeHeights", "syncScriptButtons", "notice": return
                case "readPluginAsset", "readPluginTranscript", "getWorldbook", "worldbookCatalog":
                    // A late read cannot change the frozen proposal. Still
                    // refuse access while paused and settle the caller.
                    refuseHookEdit(dict, reason: "本轮脚本已暂停，请在预览结束后重试。")
                    return
                default:
                    projection.needsReload = true
                    let issue = StoryRequestDiagnostic.ScriptIssue(.lateWrite, reason: .changed)
                    projection.workspace.requestTrace?.fail(.handoff, .workspaceChanged, script: issue)
                    refuseHookEdit(dict, reason: "本轮脚本已暂停，请在预览结束后重试。", issue: issue)
                    return
                }
            }
            if rewinding {
                switch type {
                case "setProps", "replaceTavernRegexes", "loadPreset", "savePreset":
                    refuseHookEdit(dict, reason: StoryTavernBrowserRuntime.issue("rewind"))
                    return
                case "composeInput", "inlineEvent", "syncScriptButtons", "refreshIframeHeights": return
                default: break
                }
            }
            if type == "runTask" {
                refuseHookEdit(dict, reason: "生成期间无法运行会直接改写存档的模板任务。请在本轮结束后单独运行。")
                return
            }
        }
        switch type {
        case "clearPrompts":
            removePrompts(ids: [])
            injectionCount += 1

        case "eventReceipt":
            let failed = (dict["failed"] as? Int ?? 0) > 0
            let issue = failed ? scriptSources.issue(.event, fields: dict) : nil
            if let issue { projection?.note(issue, required: dict["partial"] as? Bool == true) }
            StoryTavernBrowserRuntime.recordEvent(dict, sessionID: sessionID, issue: issue)

        case "switchSharedPersona":
            requestPersonaChange(dict)

        case "openThirdPartyExtensionMenu":
            requestPluginWorkshop(dict)

        case "changeProjectedCharacter":
            requestProjectedCharacterChange(dict)

        case "generatePluginTurn":
            handlePluginTurn(dict)

        case "savePluginTranscript", "readPluginTranscript":
            handleTranscript(dict, saving: type == "savePluginTranscript")

        case "bindCharacterWorldbook", "deleteWorldInfo", "importFromExternalUrl", "saveDataBankText":
            handleSpeakerBook(dict)

        case "saveBase64AsFile":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            let originalPage = pageID
            let target = projectedSpeaker
            startPageOperation(nativeRequest: true) { host in
                let result = await StoryPluginGalleryImageHost.save(
                    dict, service: host.activeService, sessionID: host.sessionID,
                    session: target, interactive: host.isInteractivePresented
                ) {
                    !Task.isCancelled && !host.tornDown && !host.rewinding && host.workspace == nil &&
                    host.pageID == originalPage && host.projectedSpeaker == target &&
                    host.loadedScriptRevision == host.scriptRevision && host.eligibility.requestID == nil &&
                    host.commandGenerationID == nil
                }
                await host.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
            }

        case "replaceTavernRegexes":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            let originalPage = pageID
            let target = projectedSpeaker
            startPageOperation(nativeRequest: true) { host in
                let result = await StoryTavernRegexHost.replace(
                    dict, service: host.activeService, sessionID: host.sessionID, interactive: host.isInteractivePresented,
                    speaker: target, didSaveCard: { host.projectedSpeaker = $0 }
                ) {
                    !Task.isCancelled && !host.tornDown && !host.rewinding && host.workspace?.isSealed != true &&
                    host.pageID == originalPage && host.loadedScriptRevision == host.scriptRevision &&
                    (dict["scope"] as? String != "character" || (host.projectedSpeaker == target &&
                        host.workspace == nil && host.eligibility.requestID == nil && host.commandGenerationID == nil))
                }
                if result.error == nil { host.projection?.needsReload = true }
                await host.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
            }

        case "refreshIframeHeights":
            StoryLiveWKWebViewPool.shared.remeasure(sessionID: sessionID)

        case "libraryLoaded":
            guard let id = dict["pluginID"] as? String, StoryTavernLibrary.isLibrary(id),
                  loadedScriptRevision == scriptRevision,
                  StoryDeclarativePluginStorage.loadLight().contains(where: { $0.id == id && $0.enabled }) else { return }
            loadedLibraryIDs.insert(id)

        case "helperProbe":
            let detail = StoryTavernBrowserRuntime.recordHelperProbe(dict, sessionID: sessionID)
            if !detail.isEmpty { interactiveNoticeHandler?(detail) }

        case "inflateHelper":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":"),
                  let id = dict["taskID"] as? String, let scope = dict["scope"] as? String,
                  let bytes = dict["payload"] as? String else { return }
            let token = dict["gzipToken"] as? String
            let document = pageID
            startPageOperation(nativeRequest: true) { host in
                let mounted: @MainActor @Sendable () -> Bool = {
                    !Task.isCancelled && !host.tornDown && host.pageID == document && host.workspace?.isSealed != true
                }
                @MainActor func current() -> Bool {
                    mounted() && host.loadedScriptRevision == host.scriptRevision
                }
                if let token {
                    guard current() else {
                        await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: nil)
                        return
                    }
                    let reply = await host.helperGzipPage.unpack(
                        bytes, token: token, id: id, scope: scope, service: host.activeService,
                        current: mounted, cardScope: { host.projectedCardScope }
                    )
                    guard host.pageID == document, !Task.isCancelled else { return }
                    await host.resolveHostCallRaw(callId: callID, rawJSON: current() ? reply : "null", error: nil)
                    return
                }
                let task = StoryTavernBrowserRuntime.task(id, scope: scope, preset: host.activePreset, sessionID: host.sessionID)
                var result = "null"
                let preset = host.activePreset?.summary.id
                if current(), StoryCustomScheduledTaskStore.isMasterEnabled(), task?.autoRunsInBrowser == true,
                   let source = host.helperGzipPage.source(for: task, scope: scope, preset: preset) {
                    result = await StoryTavernBrowserRuntime.unpackHelper(
                        bytes, task: task, source: source, scope: scope, presetID: preset, sessionID: host.sessionID,
                        service: host.activeService, automatic: true
                    )
                }
                guard host.pageID == document, !Task.isCancelled else { return }
                if !current() || !StoryCustomScheduledTaskStore.isMasterEnabled() ||
                    host.activePreset?.summary.id != preset ||
                    task != StoryTavernBrowserRuntime.task(id, scope: scope, preset: host.activePreset, sessionID: host.sessionID) {
                    result = "null"
                }
                await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil)
            }

        case "serviceFetch":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":"),
                  let method = dict["method"] as? String, let path = dict["path"] as? String else { return }
            let body = dict["body"] as? String
            let extrasID = dict["extrasID"] as? String
            startPageOperation(nativeRequest: true, serviceCall: callID) { host in
                let response = await StoryTavernServiceConnection.request(
                    sessionID: host.sessionID, method: method, path: path, body: body,
                    interactive: host.isInteractivePresented, networkAllowedOnBoot: host.externalAllowedOnBoot, extrasID: extrasID
                )
                await host.resolveHostCallRaw(callId: callID, rawJSON: response, error: nil)
            }

        case "abortServiceFetch":
            if let call = dict["callId"] as? String, call.hasPrefix(pageID + ":"),
               let ticket = StoryPluginTurnCenter.shared.requests[sessionID], ticket.input.callID == call {
                ticket.cancel()
            }
            if let call = dict["callId"] as? String, let id = serviceOperations[call] {
                if call == agentCallID {
                    agentCallID = nil
                    agentContinuation = nil
                }
                pageOperations[id]?.cancel()
            }

        case "readPluginAsset":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":"),
                  let digest = dict["digest"] as? String, let path = dict["path"] as? String else { return }
            if let bundle = schemeHandler.bundles[digest], let asset = StoryPluginBundleStorage.asset(in: bundle, path: path) {
                let result = StoryTavernBrowserRuntime.payload(["mime": asset.mimeType, "data": asset.data.base64EncodedString()])
                startPageOperation { host in await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil) }
            } else {
                startPageOperation { host in await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: nil) }
            }

        case "inlineEvent":
            guard let name = dict["event"] as? String, !name.isEmpty,
                  let args = dict["args"] as? [Any], JSONSerialization.isValidJSONObject(args) else { return }
            if let projection { projection.inlineEvents.append((name, args)) }
            else { StoryLiveWKWebViewPool.shared.deliver(sessionID: sessionID, eventName: name, arguments: args,
                                                        hearingScope: projectedHearingScope) }

        case "hookDone":
            guard let phaseID = dict["phaseID"] as? String, phaseID == pendingPhaseID else { return }
            if let projection, projection.running, eligibility.requestID == projection.workspace.requestID,
               let work = dict["requestWork"] as? Bool {
                projection.webWork = work
                projection.output = dict["output"] as? Bool
                projection.tools = Set(dict["tools"] as? [String] ?? [])
            }
            if dict["failedPhase"] as? Bool == true, let projection, projection.running {
                projection.phaseFailed = true
                let stage: StoryRequestDiagnostic.Stage = dict["boot"] as? Bool == true ? .hostBoot :
                    (eligibility.preparing(projection.workspace.requestID) ? .beforeGeneration : .worldInfo)
                projection.workspace.requestTrace?.fail(stage, .scriptFailure, script: projection.issue)
            }
            finishHook(timedOut: false)

        case "claimLifecycle":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            startPageOperation { host in
                var result = "null"
                if host.workspace == nil, host.pendingPhaseID != nil, let id = dict["pluginID"] as? String,
                   let raw = dict["revision"] as? String, let revision = UUID(uuidString: raw),
                   host.setupTickets[id] == revision,
                   let events = StoryDeclarativePluginStorage.claimLifecycle(forPluginID: id, revision: revision) {
                    host.setupTickets.removeValue(forKey: id)
                    result = StoryTavernBrowserRuntime.payload(events)
                }
                await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil)
            }

        case "scriptError":
            guard let phaseID = dict["phaseID"] as? String, phaseID == pendingPhaseID,
                  let pluginID = dict["pluginID"] as? String else { return }
            let summary = dict["kind"] as? String == "load" ? "扩展脚本加载失败" : "扩展事件执行失败"
            projection?.note(scriptSources.issue(dict["kind"] as? String == "load" ? .load : .event, fields: dict), required: true)
            pluginErrorsByID[pluginID] = summary
            interactiveNoticeHandler?(summary)

        case "runtimeIssue":
            let rawID = dict["pluginID"] as? String ?? ""
            let operation = (dict["kind"] as? String).flatMap(StoryRequestDiagnostic.ScriptIssue.Operation.init(rawValue:))
            let issue = operation.map { scriptSources.issue($0, fields: dict) }
            let known = (issue == nil || issue?.source == .plugin)
                && scriptSources.plugins.contains { $0.id == rawID && !$0.card }
            let summary = StoryTavernBrowserRuntime.issue(
                dict["reason"] as? String == "extras" ? "extras" : dict["kind"] as? String,
                reason: dict["reason"] as? String
            )
            let output = dict["stage"] as? String == "output" || operation == .output || operation == .formatter
            if let issue {
                let required = output || [.request, .metadata, .pendingExtra, .state, .messageState].contains(issue.operation)
                    || (issue.operation == .interceptor && issue.reason != .missing)
                projection?.note(issue, required: required)
            }
            if known {
                pluginErrorsByID[rawID] = summary
                if let kind = dict["kind"] as? String,
                   ["load","library","dependency","asset","lifecycle","lifecycleTimeout","lifecycleStale"].contains(kind) {
                    startupErrors[rawID] = summary
                }
            }
            let phase: StoryPluginExecutionEntry.Phase = output ? .postReply :
                (projection == nil ? .scriptButton : .preGeneration)
            StoryPluginExecutionLogCenter.shared.record(.init(sessionID: sessionID,
                pluginID: known ? StoryPluginExecutionEntry.browserKey(for: rawID) : "preset-host",
                pluginName: issue?.origin ?? "预设与脚本",
                phase: phase, engine: .wkWebViewHost, status: .failed, detailSummary: summary, scriptIssue: issue))
            interactiveNoticeHandler?(summary)

        case "composeInput":
            if let text = dict["value"] as? String {
                if let projection { projection.proposedInput = text }
                else { StoryHostLiveBridgeState.shared.compose(text, for: sessionID) }
            }

        case "writeCardField":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            let answer: String
            let failure: String?
            do {
                guard let session = projectedSpeaker, session.id == sessionID,
                      let access = StoryCardExtensionAccess(session: session), loadedScriptRevision == scriptRevision else {
                    throw StoryCardExtensionAccess.Failure.inaccessible
                }
                let state = workspace?.scriptState ?? StoryTavernScriptState.load(sessionID)
                let change = try access.modification(dict, state: state)
                if let workspace {
                    try workspace.saveScriptData(change.record, key: change.key)
                } else {
                    try StoryTavernScriptState.save(change.record, key: change.key, sessionID: sessionID)
                }
                loadedScriptRevision = scriptRevision
                variableChangeCount += 1
                answer = StoryTavernBrowserRuntime.payload(change.record)
                failure = nil
            } catch {
                answer = "null"
                failure = "角色、字段权限或本局数据有变化，未写入。请核对后重新打开插件。"
            }
            startPageOperation(nativeRequest: true) { host in
                await host.resolveHostCallRaw(callId: callID, rawJSON: answer, error: failure)
            }

        case "scriptVariables":
            guard let preset = activePreset, loadedScriptRevision == scriptRevision else { return }
            do {
                try StoryTavernBrowserRuntime.saveScriptData(dict, sessionID: sessionID, preset: preset,
                                                            cardScope: projectedCardScope, workspace: workspace)
                loadedScriptRevision = scriptRevision
                variableChangeCount += 1
            } catch {
                projection?.needsReload = true
                workspace?.cancel()
                interactiveNoticeHandler?(StoryTavernBrowserRuntime.issue("state"))
            }

        case "setProps":
            guard StoryCustomScheduledTaskStore.isMasterEnabled(),
                  let id = dict["name"] as? String, let props = dict["props"] as? [String: Any] else { return }
            let scope = dict["scope"] as? String ?? "preset"
            if scope == "character" || scope == "global" {
                let target: StoryCustomTaskScope = scope == "global" ? .global : .character(sessionID)
                let prior = projection?.customTasks.last(where: { $0.scope == target && $0.task.id == id })
                guard var task = prior?.task ?? StoryTavernBrowserRuntime.task(id, scope: scope, preset: activePreset, sessionID: sessionID) else { return }
                let original = prior?.original ?? task
                StoryTaskJSWebViewRepresentable.Coordinator.mergeJSProps(props, into: &task)
                if let projection {
                    projection.customTasks.removeAll { $0.scope == target && $0.task.id == id }
                    projection.customTasks.append((task, target, original))
                } else {
                    StoryCustomScheduledTaskStore.upsert(task, scope: target)
                }
            } else if var next = activePreset, hasRealPreset,
                      let index = next.scheduledTasks.firstIndex(where: { $0.id == id }) {
                let original = next
                StoryTaskJSWebViewRepresentable.Coordinator.mergeJSProps(props, into: &next.scheduledTasks[index])
                activePreset = next
                didMutatePreset = true
                presetChangeCount += 1
                if commitImmediately, let service = activeService {
                    let updated = next
                    enqueueSave { _ = try? await service.editStoryPreset(updated, replacing: original) }
                }
            }

        case "runTask":
            guard let id = dict["name"] as? String, let callID = dict["callId"] as? String else { return }
            let scope = dict["scope"] as? String ?? "preset"
            startPageOperation(nativeRequest: true) { host in await host.runNativeTemplate(id: id, scope: scope, callID: callID) }

        case "syncWebStorage":
            if let items = dict["items"] as? [String: Any] {
                if let projection { projection.storage = items }
                else if !StoryTaskJSWebViewRepresentable.Coordinator.persistWebStorageFromJS(items, page: &preferencePage) {
                    reportStorageFailure()
                }
            }

        case "savePreset":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            guard hasRealPreset, activeService != nil, let version = activePreset,
                  let edit = StoryTavernPresetWrite(dict, version: version) else {
                refuseHookEdit(dict, reason: StoryTavernPresetWrite.failure)
                return
            }
            applySyncPresetEntries(order: edit.order, prompts: edit.prompts,
                                   extensionChanges: edit.extensionChanges, receipt: callID)

        case "syncPresetEntries":
            let orderArray = (dict["order"] as? [[String: Any]]) ?? []
            let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
            applySyncPresetEntries(order: orderArray, prompts: promptsArray, extensionChanges: dict["extensionChanges"])

        case "replaceVariables":
            guard !reviewingChatWrite else {
                interactiveNoticeHandler?("请等聊天记录审核完成后再更改本局变量。")
                return
            }
            if let rawVars = dict["variables"] as? [String: Any] {
                applyReplaceVariables(rawVars)
                if workspace == nil, commitImmediately, didMutateVariables, let service = activeService {
                    let pending = StoryVariableSnapshot(sessionID: sessionID, values: activeVariables)
                    enqueueSave { try? await service.importStoryVariables(pending) }
                }
            }

        case "replaceGlobalVariables":
            if let rawVars = dict["variables"] as? [String: Any] {
                var nextGlobals: [String: String] = [:]
                for (key, value) in rawVars {
                    if let s = value as? String { nextGlobals[key] = s }
                    else if let n = value as? NSNumber { nextGlobals[key] = n.stringValue }
                    else if JSONSerialization.isValidJSONObject(value),
                            let data = try? JSONSerialization.data(withJSONObject: value),
                            let json = String(data: data, encoding: .utf8) {
                        nextGlobals[key] = json
                    }
                }
                if let projection { projection.globals = nextGlobals }
                else { StoryGlobalVariablesStore.save(nextGlobals) }
                variableChangeCount += 1
            }

        case "syncScriptButtons":
            if let names = dict["buttons"] as? [String] {
                if let projection { projection.buttonNames = names }
                else { StoryHostLiveBridgeState.shared.updateButtons(names, for: sessionID) }
            }

        case "callGenericPopup":
            let callId = (dict["callId"] as? String) ?? ""
            let html = (dict["html"] as? String) ?? ""
            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let kindRaw = (dict["popupType"] as? String) ?? "text"
            let defaultInput = (dict["inputValue"] as? String) ?? ""
            let okTitle = (dict["okButton"] as? String) ?? "确定"
            let cancelTitle = (dict["cancelButton"] as? String) ?? "取消"
            handleCallGenericPopup(
                callId: callId,
                title: title.isEmpty ? "扩展交互弹窗" : title,
                message: html,
                kindRaw: kindRaw,
                defaultInput: defaultInput,
                okTitle: okTitle,
                cancelTitle: cancelTitle
            )

        case "loadPreset":
            guard let callId = dict["callId"] as? String, callId.hasPrefix(pageID + ":") else { return }
            // Decide before the next WebKit message. A fire-and-forget call
            // can be followed immediately by hookDone or virtualBackendFetch.
            let loaded = handleLoadPreset(name: dict["name"] as? String ?? "")
            let received = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(callId)
            runScriptIgnoringResult("window.__stResolveHostCall?.(\(received), \(loaded ? "true" : "false"), null);")

        case "saveMetadata":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            enqueueSave { [weak self] in
                guard let self else { return }
                let result = await self.metadataPage.save(
                    dict, sessionID: self.sessionID, service: self.activeService, workspace: self.workspace
                )
                guard !Task.isCancelled, !self.tornDown, callID.hasPrefix(self.pageID + ":") else { return }
                if !result.saved {
                    let stale = dict["revision"] as? String != self.metadataPage.projection["revision"]
                    self.projection?.note(.init(.metadata, reason: stale ? .changed : .rejected), required: true)
                }
                await self.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: nil)
            }

        case "savePendingExtra":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            var saved = false
            if let workspace, let raw = dict["turn_id"] as? String, let id = UUID(uuidString: raw),
               let previous = dict["previous"] as? String, let json = dict["json"] as? String {
                do {
                    try workspace.savePendingExtra(Data(json.utf8), replacing: Data(previous.utf8), turnID: id)
                    saved = true
                } catch StoryTurnError.staleCount {
                    projection?.note(.init(.pendingExtra, reason: .changed), required: true)
                } catch {
                    projection?.note(.init(.pendingExtra, reason: .rejected), required: true)
                }
            }
            let receipt = saved ? #"{"saved":true}"# : #"{"saved":false}"#
            startPageOperation { host in
                await host.resolveHostCallRaw(callId: callID, rawJSON: receipt, error: nil)
            }

        case "replaceMessageVariables":
            guard let write = StoryHostMessageWrite(dict), write.callID.hasPrefix(pageID + ":") else { return }
            if let workspace, let pending = workspace.pendingUser, pending.id == write.turnID, write.isUser {
                guard !pending.isHearingProjection, !pending.isSystem else {
                    refuseHookEdit(dict, reason: StoryTavernBrowserRuntime.issue("hearing"))
                    return
                }
                let saved = try? workspace.savePendingVariables(write.next, replacing: write.previous)
                if saved != nil { variableChangeCount += 1 }
                let reply = write.reply(current: workspace.pendingUser, saved: saved != nil)
                startPageOperation { host in
                    await host.resolveHostCallRaw(callId: write.callID, rawJSON: reply, error: nil)
                }
                return
            }
            guard !rewinding else {
                refuseHookEdit(dict, reason: StoryTavernBrowserRuntime.issue("rewind"))
                return
            }
            enqueueSave { [weak self] in
                guard let self, !self.tornDown, !self.rewinding, self.workspace?.isSealed != true else { return }
                var success = false
                if let service = self.activeService, let original = self.snapshotTurnsByID[write.turnID],
                   let reply = try? await write.save(expected: original, sessionID: self.sessionID, service: service),
                   !Task.isCancelled, !self.tornDown, self.snapshotTurnsByID[write.turnID] == original {
                    success = reply.saved
                    if original != reply.turn {
                        if success { self.variableChangeCount += 1 }
                        StoryHostLiveBridgeState.shared.publish(sessionID: self.sessionID, original: original, updated: reply.turn)
                    }
                }
                let json = write.reply(current: self.snapshotTurnsByID[write.turnID], saved: success)
                await self.resolveHostCallRaw(callId: write.callID, rawJSON: json, error: nil)
            }

        case "setChatMessages":
            if let updates = dict["updates"] as? [[String: Any]] {
                for row in updates {
                    guard let turnIDStr = row["turn_id"] as? String,
                          let turnID = UUID(uuidString: turnIDStr),
                          let isUser = row["is_user"] as? Bool,
                          let text = row["message"] as? String else { continue }
                    if let workspace, workspace.pendingUser?.id == turnID {
                        do {
                            guard isUser, workspace.pendingUser?.isHearingProjection == false, workspace.pendingUser?.isSystem == false,
                                  eligibility.preparing(workspace.requestID), collectingHookWrites else {
                                throw StoryTurnError.staleCount
                            }
                            try workspace.setPendingText(text)
                            messageEditCount += 1
                        } catch {
                            refuseHookEdit(dict, reason: StoryTavernBrowserRuntime.issue("pendingText"))
                        }
                        continue
                    }
                    if rewinding {
                        refuseHookEdit(dict, reason: StoryTavernBrowserRuntime.issue("rewind"))
                        continue
                    }
                    guard let snapshot = snapshotTurnsByID[turnID], !snapshot.isSystem,
                          (isUser ? snapshot.userText : snapshot.assistantText) != nil else { continue }
                    if commitImmediately, let service = activeService {
                        enqueueSave { [weak self] in
                            guard let self, !self.rewinding, self.workspace?.isSealed != true,
                                  let original = self.snapshotTurnsByID[turnID], !original.isSystem else { return }
                            if let saved = try? await service.editStoryTurn(
                                sessionID: self.sessionID, turnID: turnID,
                                action: isUser ? text : nil, narration: isUser ? nil : text, expected: original
                            ), !Task.isCancelled, self.snapshotTurnsByID[turnID] == original {
                                StoryHostLiveBridgeState.shared.publish(sessionID: self.sessionID, original: original, updated: saved)
                            }
                        }
                        continue
                    }
                    var current = pendingTurnEdits[turnID] ?? (nil, nil)
                    if isUser { current.action = text } else { current.narration = text }
                    pendingTurnEdits[turnID] = current
                    messageEditCount += 1
                }
            }

        case "extensionPromptEdit":
            if extensionPromptEdits.apply(dict, sessionID: sessionID, scope: projectedCardScope, workspace: workspace),
               dict["action"] as? String == "set" { injectionCount += 1 }

        case "injectPrompts":
            if let items = dict["items"] as? [[String: Any]] {
                let parsed: [StoryHostPromptInjection] = items.compactMap { raw in
                    guard let id = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !id.isEmpty,
                          let content = raw["content"] as? String else { return nil }
                    let role = (raw["role"] as? String) ?? "system"
                    let position = (raw["position"] as? String) ?? "before_prompt"
                    let depth = (raw["depth"] as? Int) ?? (raw["depth"] as? NSNumber)?.intValue ?? 0
                    let order = (raw["order"] as? Int) ?? (raw["order"] as? NSNumber)?.intValue ?? 0
                    return StoryHostPromptInjection(id: id, role: role, content: content, position: position, depth: depth,
                                                    order: order, scope: projectedCardScope)
                }
                if !parsed.isEmpty {
                    injectionCount += parsed.count
                    upsertPrompts(parsed)
                }
            }

        case "uninjectPrompts":
            if let ids = dict["ids"] as? [String], !ids.isEmpty {
                removePrompts(ids: ids)
            }

        case "notice":
            if let msg = dict["message"] as? String, !msg.isEmpty {
                interactiveNoticeHandler?(msg)
            }

        case "agentToolRequest":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":"),
                  serviceOperations[callID] == nil else { return }
            guard acceptsAgentRequest, agentCallID == nil, let body = dict["body"] as? String,
                  Set(dict.keys).isSubset(of: ["type", "pageID", "callId", "body"]) else {
                startPageOperation { host in
                    await host.resolveHostCallRaw(callId: callID, rawJSON: "null",
                                                  error: "独立工具请求仅在当前插件面板空闲时可用。")
                }
                return
            }
            agentCallID = callID
            startPageOperation(nativeRequest: true, serviceCall: callID) { host in
                await host.handleAgentRequest(callID: callID, body: body)
            }

        case "generateRaw":
            guard let callId = dict["callId"] as? String, callId.hasPrefix(pageID + ":") else { return }
            startPageOperation(nativeRequest: true, serviceCall: callId) { host in
                await host.handleGenerateRaw(callId: callId, message: dict)
            }

        case "getWorldbook", "upsertWorldbookEntries", "bindChatWorldbook", "createLocalWorldbook",
             "previewWorldbook", "reviewWorldbookDeletion":
            guard let callID = dict["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
            let binding = type == "bindChatWorldbook"
            let stateChange = binding || type == "createLocalWorldbook"
            let deleting = type == "reviewWorldbookDeletion" || dict["deleteApprovals"] != nil
            let name = (dict["name"] as? String) ?? (stateChange || deleting ? "" : "default")
            let writing = type == "upsertWorldbookEntries"
            let entries = writing ? dict["entries"] as? [[String: Any]] : nil
            guard !writing || entries != nil else {
                refuseHookEdit(dict, reason: "世界书条目列表无效。")
                return
            }
            startPageOperation(nativeRequest: deleting) { host in
                let document = host.pageID
                let projection = host.projection
                let result = await StoryTavernBrowserRuntime.worldbook(
                    host.activeService, sessionID: host.sessionID, name: name, entries: entries, session: host.projectedSpeaker,
                    workspace: host.workspace, bindChatBook: binding, request: dict,
                    approvals: host.worldbookApprovals, interactive: host.isInteractivePresented,
                    isCurrent: {
                        guard !Task.isCancelled, host.pageID == document, host.projection === projection,
                              !(stateChange || deleting) || host.loadedScriptRevision == host.scriptRevision else { return false }
                        if !deleting { return true }
                        guard host.isPageLoaded, projection == nil, host.eligibility.requestID == nil,
                              host.commandGenerationID == nil, host.pendingPhaseID == nil else { return false }
                        return host.commandCall?.running == true || (host.isInteractivePresented &&
                            !host.webView.isHidden && host.webView.superview?.isHidden == false && host.webView.isUserInteractionEnabled)
                    }
                )
                guard host.pageID == document, host.projection === projection else { return }
                if stateChange && result.error == nil { host.loadedScriptRevision = host.scriptRevision }
                await host.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
            }
        case "worldbookCatalog":
            let callID = (dict["callId"] as? String) ?? ""
            let character = (dict["name"] as? String) ?? ""
            startPageOperation { host in
                let result = await StoryTavernBrowserRuntime.catalog(
                    host.activeService, sessionID: host.sessionID, character: character, session: host.projectedSpeaker,
                    workspace: host.workspace
                )
                await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil)
            }
        case "requestEventBoundary":
            guard let id = dict["callId"] as? String, id.hasPrefix(pageID + ":") else { return }
            let accepted = checkHookWrites()
            startPageOperation { host in
                await host.resolveHostCallRaw(callId: id, rawJSON: accepted ? "true" : "false", error: nil)
            }

        case "virtualBackendFetch":
            handleVirtualBackendFetch(dict)

        case "virtualBackendAbort":
            if let turnReqID = dict["turnReqId"] as? String,
               activeVirtualRequestContext?.turnReqID == turnReqID,
               let reqID = dict["reqId"] as? String {
                activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)?.cancel()
                finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: true)
            }

        case "virtualExternalFetch":
            handleVirtualExternalFetch(dict)

        case "virtualTurnNotHooked":
            if let turnReqID = dict["turnReqId"] as? String {
                fallbackIfNotStarted(turnReqID)
            }

        case "virtualTurnChunk":
            handleVirtualTurnChunk(dict)

        case "virtualTurnDone":
            handleVirtualTurnDone(dict)

        case "processedPartial":
            handleProcessedPartial(dict)

        case "processedReply":
            finishProcessedReply(dict)

        case "virtualTurnError":
            handleVirtualTurnError(dict)

        default:
            break
        }
    }

    // MARK: - Virtual Fetch Handlers (Main Vault Bridge + External Sub-API Proxy)

    private func handleVirtualBackendFetch(_ dict: [String: Any]) {
        guard let reqID = dict["reqId"] as? String else { return }
        guard let ctx = activeVirtualRequestContext,
              let turnReqID = dict["turnReqId"] as? String, turnReqID == ctx.turnReqID,
              activeVirtualTurns[turnReqID] != nil, ctx.backendStreamTasks[reqID] == nil else {
            sendJSStreamError(reqID: reqID, message: "No active story generation context.")
            return
        }
        guard checkHookWrites() else {
            sendJSStreamError(reqID: reqID, message: "Expired generation workspace.")
            abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
            return
        }
        let rawBodyText = (dict["body"] as? String) ?? "{}"
        let pluginData = Data(rawBodyText.utf8)
        ctx.trace?.step(.adapt)
        guard (try? JSONSerialization.jsonObject(with: pluginData)) is [String: Any] else {
            ctx.trace?.fail(.adapt, .requestRejected)
            abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
            return
        }
        // shouldRegister and the final hook have both run. A name from this
        // message can narrow the live capability set, never expand it.
        let registered = ctx.scriptToolNames.intersection(dict["registered"] as? [String] ?? [])
        let collisions = Set(dict["conflicts"] as? [String] ?? [])
        let formatted = Set(dict["wrappers"] as? [String] ?? [])
        let reconciled = StoryToolCoordinationGuard.reconcile(
            originalBody: ctx.originalBody,
            pluginBody: pluginData,
            nativeToolNames: ctx.nativeToolNames,
            registeredScriptTools: registered
        )
        // Use the preset snapshot from the start of this request. A later script
        // edit cannot turn off cleanup of a control tag it was asked to handle.
        // Consent, transport and the native tool continuation see the same bytes.
        let backendBody: Data
        do {
            if let preset = ctx.processingPreset {
                backendBody = try preset.sanitizeBrowserWireBody(reconciled.mergedBody)
            } else {
                backendBody = reconciled.mergedBody
            }
        } catch {
            ctx.trace?.fail(.adapt, .requestRejected)
            sendJSStreamError(reqID: reqID, message: "Invalid request processing result.")
            abortVirtualTurn(turnReqID, error: StoryGenerationError.browserUnavailable)
            return
        }
        let policy: StoryTurnToolPolicy
        let adapter: StoryTavernWireAdapter
        do {
            policy = try StoryTurnToolPolicy(original: ctx.originalBody, final: backendBody, native: ctx.nativeToolNames,
                registered: registered, collisions: collisions, formatOnly: formatted, trace: ctx.trace)
            adapter = try StoryTavernWireAdapter(configuration: ctx.configuration, chat: backendBody, history: ctx.history)
        } catch {
            ctx.trace?.fail(.adapt, .unrepresentable)
            sendJSStreamError(reqID: reqID, message: "Tool selection is inconsistent.")
            abortVirtualTurn(turnReqID, error: error)
            return
        }
        let modelApproval = StoryToolCoordinationGuard.approvalForBackendFetch(
            previousAttempts: ctx.attemptCount, originalBody: ctx.originalBody,
            mergedBody: backendBody, configuredModel: ctx.configuration.model
        )
        var updatedCtx = ctx
        updatedCtx.attemptCount += 1
        let comparison = backendBody == reconciled.mergedBody ? reconciled.comparison :
            StoryToolCoordinationGuard.compareRequestBodies(originalBody: ctx.originalBody, mergedBody: backendBody)
        updatedCtx.attempts[reqID] = NetworkAttempt(index: updatedCtx.attemptCount, comparison: comparison)
        activeVirtualRequestContext = updatedCtx

        let config = ctx.configuration
        let approval = ctx.requireDirectApproval
        let dispatchHeaders: @MainActor @Sendable (Int, String, String?) -> Void = { [weak self] status, contentType, retry in
            guard self?.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) == true else { return }
            self?.activeVirtualRequestContext?.attempts[reqID]?.received = true
            self?.activeVirtualRequestContext?.attempts[reqID]?.httpFailure = !(200..<300).contains(status)
            self?.sendJSStreamHeaders(reqID: reqID, status: status, contentType: contentType, retryAfter: retry)
        }
        let dispatchChunk: @MainActor @Sendable (String) -> Void = { [weak self] b64 in
            guard self?.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) == true else { return }
            self?.sendJSStreamChunk(reqID: reqID, base64Chunk: b64)
        }
        let task = Task { @MainActor [weak self] in
            do {
                guard !Task.isCancelled, let self, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                if let modelApproval {
                    try await StoryHostModelApproval.confirm(modelApproval, configuration: config,
                        body: adapter.body, sessionID: self.sessionID, interactive: self.isInteractivePresented)
                }
                guard !Task.isCancelled, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                guard self.projection?.settingsMatch != false, self.loadedScriptRevision == self.scriptRevision else {
                    ctx.trace?.fail(.handoff, self.projection?.settingsMatch == false ? .settingsChanged : .scriptChanged)
                    throw StoryGenerationError.browserUnavailable
                }
                guard self.projection?.needsReload != true, self.checkHookWrites() else {
                    ctx.trace?.fail(.handoff, .workspaceChanged)
                    throw StoryGenerationError.browserUnavailable
                }
                // Denied retries must not replace the previous tool context or mutate the body
                // used by a native continuation.
                self.activeVirtualRequestContext?.policies[reqID] = policy
                self.activeVirtualRequestContext?.bodies[reqID] = backendBody
                self.activeVirtualRequestContext?.latestBackendRequestID = reqID
                self.activeVirtualRequestContext?.lastUpstreamError = nil
                let send = self.sendBackend
                try await StoryRequestTrace.$current.withValue(ctx.trace) {
                    try await send(adapter, approval, { status, contentType, retry in
                        await dispatchHeaders(status, contentType, retry)
                    }, { chunkData in
                        await dispatchChunk(chunkData.base64EncodedString())
                    })
                }
                guard !Task.isCancelled, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                self.activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)
                self.finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: false)
                self.sendJSStreamEnd(reqID: reqID)
            } catch {
                guard !Task.isCancelled, let self, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                self.activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)
                self.finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: true)
                if self.activeVirtualRequestContext?.latestBackendRequestID == reqID {
                    self.activeVirtualRequestContext?.lastUpstreamError = error
                }
                self.sendJSStreamError(reqID: reqID, message: StoryAuxiliaryModelFailure.safeMessage(for: error))
            }
        }
        activeVirtualRequestContext?.backendStreamTasks[reqID] = task
    }

    private func ownsBackendStream(turnReqID: String, reqID: String) -> Bool {
        activeVirtualRequestContext?.turnReqID == turnReqID &&
            activeVirtualRequestContext?.backendStreamTasks[reqID] != nil && activeVirtualTurns[turnReqID] != nil
    }

    private func handleVirtualExternalFetch(_ dict: [String: Any]) {
        guard let reqID = dict["reqId"] as? String, externalFetchTasks[reqID] == nil else { return }
        guard externalAllowedOnBoot, StoryPluginBridgeSettings.allowsExternalNetwork() else {
            sendJSExternalResponse(reqID: reqID, status: 403, headers: [:], bodyBase64: Data("{\"error\":\"External network disabled in YueJing settings\"}".utf8).base64EncodedString())
            return
        }
        let rawURLString = (dict["url"] as? String) ?? ""
        let targetURL = Self.resolveExternalURL(rawURLString)
        guard let url = targetURL, url.user == nil, url.password == nil, url.host != nil,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            sendJSExternalError(reqID: reqID, message: "Unsupported external URL scheme")
            return
        }

        let method = ((dict["method"] as? String) ?? "GET").uppercased()
        let headers = (dict["headers"] as? [String: String]) ?? [:]
        let bodyString = dict["body"] as? String

        let task = Task { @MainActor [weak self] in
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 120
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 60
            for (k, v) in headers {
                let lower = k.lowercased()
                if lower != "host" && lower != "content-length" {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
            if let bodyString, method != "GET", method != "HEAD" {
                req.httpBody = Data(bodyString.utf8)
            }

            do {
                try Task.checkCancellation()
                guard StoryPluginBridgeSettings.allowsExternalNetwork() else { throw CancellationError() }
                let (data, response) = try await session.data(for: req)
                try Task.checkCancellation()
                guard StoryPluginBridgeSettings.allowsExternalNetwork() else { throw CancellationError() }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                var respHeaders: [String: String] = [:]
                if let fields = http?.allHeaderFields {
                    for (k, v) in fields {
                        if let ks = k as? String, let vs = v as? String,
                           !["set-cookie", "set-cookie2", "authorization", "proxy-authorization"].contains(ks.lowercased()) {
                            respHeaders[ks] = vs
                        }
                    }
                }
                let b64 = data.base64EncodedString()
                guard !Task.isCancelled else { return }
                self?.externalFetchTasks.removeValue(forKey: reqID)
                self?.sendJSExternalResponse(reqID: reqID, status: status, headers: respHeaders, bodyBase64: b64)
            } catch {
                guard !Task.isCancelled else { return }
                self?.externalFetchTasks.removeValue(forKey: reqID)
                self?.sendJSExternalError(reqID: reqID, message: StoryAuxiliaryModelFailure.safeMessage(for: error))
            }
        }
        externalFetchTasks[reqID] = task
    }

    private func handleVirtualTurnChunk(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              var entry = activeVirtualTurns[turnReqID], !entry.completing, entry.verifiedReply == nil, entry.validationTask == nil,
              activeVirtualRequestContext?.turnReqID == turnReqID else { return }
        let status = (dict["status"] as? Int) ?? 200
        let contentType = (dict["contentType"] as? String) ?? "text/event-stream"
        let chunkText = (dict["textChunk"] as? String) ?? ""
        guard (200..<300).contains(status), !chunkText.isEmpty else { return }

        entry.streamedContentType = contentType
        let tail = entry.accumulatedRaw.suffix(7)
        let sample = (tail.count == 7 ? "x" : "") + String(tail) + chunkText
        let isStream = entry.parser != nil || StoryVirtualResponseParser.isEventStream(sample, contentType: contentType)
        entry.accumulatedRaw += chunkText
        if isStream {
            let input = entry.parser == nil ? entry.accumulatedRaw : chunkText
            var parser = entry.parser ?? StoryModelSSEParser(format: .stream, allowsTools: entry.allowsTools, includeReasoning: false)
            var cursor = entry.stream
            var packets: [[String: Any]] = []
            var shouldEmitPartial = false
            do {
                for byte in input.utf8 {
                    guard try parser.feed(byte) else { continue }
                    shouldEmitPartial = true
                    if entry.preprocessOutput, let delta = cursor.append(parser) {
                        packets.append(["id": turnReqID, "sequence": cursor.sequence, "delta": delta])
                    }
                }
            } catch {
                // Preserve the preview only. Final validation replays the full transformed response.
                entry.parser = parser
                activeVirtualTurns[turnReqID] = entry
                return
            }
            entry.parser = parser
            let currentText = parser.text
            if shouldEmitPartial, !currentText.isEmpty {
                if entry.preprocessOutput {
                    // One transport read may contain several complete SSE
                    // events. Batch the WebKit hop, never the processor calls.
                    entry.stream = cursor
                    let args = StoryTavernBrowserRuntime.payload(packets)
                    runScriptIgnoringResult("for (const packet of \(args)) { window.__yjProcessPartial(packet); }")
                } else {
                    if dict["streamEvent"] as? Bool == true {
                        // The public event entry intentionally ignores uncommitted
                        // workspaces. Bind stream callbacks to the virtual turn instead.
                        let payload = StoryTavernBrowserRuntime.payload([turnReqID, currentText])
                        runScriptIgnoringResult("window.__yjProcessPreview?.(...\(payload));")
                    }
                    enqueuePreview(currentText, id: turnReqID, entry: &entry)
                }
            }
        }
        activeVirtualTurns[turnReqID] = entry
    }

    private func handleProcessedPartial(_ dict: [String: Any]) {
        guard let id = dict["turnReqId"] as? String, activeVirtualRequestContext?.turnReqID == id,
              var entry = activeVirtualTurns[id], entry.preprocessOutput, !entry.completing,
              let text = dict["text"] as? String, let number = dict["sequence"] as? Int,
              entry.stream.acceptsPreview(number) else { return }
        enqueuePreview(text, id: id, entry: &entry)
        activeVirtualTurns[id] = entry
    }

    private func enqueuePreview(_ text: String, id: String, entry: inout ActiveVirtualTurn) {
        guard !entry.lastPreview.utf8.elementsEqual(text.utf8) else { return }
        entry.lastPreview = text
        let previous = entry.previewTask
        let deliver = entry.onPartial
        entry.previewTask = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled, self?.activeVirtualTurns[id] != nil,
                  self?.activeVirtualRequestContext?.turnReqID == id else { return }
            await deliver(text)
        }
    }

    private func completeAfterPreviews(_ result: Result<StoryVirtualGenerationResult?, Error>,
                                       id: String, entry: ActiveVirtualTurn) {
        var closing = entry
        closing.completing = true
        activeVirtualTurns[id] = closing
        let last = closing.previewTask
        Task { @MainActor [weak self] in
            await last?.value
            guard let live = self?.activeVirtualTurns.removeValue(forKey: id) else { return }
            live.continuation.resume(with: result)
        }
    }

    private func handleVirtualTurnDone(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              var entry = activeVirtualTurns[turnReqID], entry.verifiedReply == nil, entry.validationTask == nil, !entry.completing,
              let ctx = activeVirtualRequestContext, ctx.turnReqID == turnReqID else { return }
        let status = (dict["status"] as? Int) ?? 200
        let contentType = (dict["contentType"] as? String) ?? entry.streamedContentType ?? "text/event-stream"
        let fullText = (dict["fullText"] as? String) ?? entry.accumulatedRaw
        guard (200..<300).contains(status) else {
            abortVirtualTurn(turnReqID, error: StoryModelTransportError.http(status))
            return
        }

        guard status != 206 else {
            abortVirtualTurn(turnReqID, error: StoryModelTransportError.truncated)
            return
        }
        let effectiveRaw = fullText.isEmpty ? entry.accumulatedRaw : fullText
        let originalID = dict["sourceRequest"] as? String
        let sourceID = originalID ?? (ctx.policies.count == 1 ? ctx.policies.keys.first : nil)
        let input = VirtualReplyInput(id: turnReqID, sequence: entry.stream.sequence, raw: effectiveRaw,
            type: contentType, original: ctx.originalBody, native: ctx.nativeToolNames,
            policy: sourceID.flatMap { ctx.policies[$0] }, body: sourceID.flatMap { ctx.bodies[$0] },
            restored: originalID == nil && dict["restored"] as? Bool == true, error: ctx.lastUpstreamError, trace: ctx.trace)
        entry.accumulatedRaw = ""
        entry.validationTask = Task { @MainActor [weak self] in
            do {
                let result = try await input.validate()
                guard !Task.isCancelled, let self, self.activeVirtualRequestContext?.turnReqID == turnReqID,
                      var live = self.activeVirtualTurns[turnReqID], !live.completing else { return }
                live.validationTask = nil
                live.verifiedReply = result.decision.outcome
                live.formatOnly = result.decision.formatted
                live.continuationBody = result.continuation
                self.activeVirtualTurns[turnReqID] = live
                self.runScriptIgnoringResult("window.__yjProcessReply(\(result.arguments));")
            } catch {
                guard !Task.isCancelled, let self, self.activeVirtualRequestContext?.turnReqID == turnReqID,
                      var live = self.activeVirtualTurns[turnReqID], !live.completing else { return }
                live.validationTask = nil
                // Never flush a withheld raw tail around an output processor.
                if !live.preprocessOutput, let preview = live.parser?.text, !preview.isEmpty {
                    self.enqueuePreview(preview, id: turnReqID, entry: &live)
                }
                self.completeAfterPreviews(.failure(error), id: turnReqID, entry: live)
            }
        }
        activeVirtualTurns[turnReqID] = entry
    }

    /// The page and its continuation stay on the UI actor. Parse the completed
    /// stream, check the entire call batch and serialize the payload off it.
    private struct VirtualReplyInput: Sendable {
        let id: String
        let sequence: Int
        let raw: String
        let type: String
        let original: Data
        let native: Set<String>
        let policy: StoryTurnToolPolicy?
        let body: Data?
        let restored: Bool
        let error: Error?
        let trace: StoryRequestTrace?

        nonisolated func validate() async throws -> (decision: StoryTurnToolPolicy.Decision, continuation: Data?, arguments: String) {
            try Task.checkCancellation()
            trace?.step(.response)
            let received = try StoryVirtualResponseParser.validatedResponse(
                rawBody: raw, contentType: type, allowsTools: true, includeReasoning: false
            )
            try Task.checkCancellation()
            let decision: StoryTurnToolPolicy.Decision
            let continuation: Data?
            if let policy, let body {
                trace?.step(.tools)
                decision = try policy.resolve(received, restored: restored, trace: trace)
                continuation = decision.outcome.toolCalls.contains(where: { native.contains($0.name) })
                    ? StoryToolCoordinationGuard.nativeFollowUpBody(body, scriptTools: policy.nonNativeNames) : nil
            } else {
                // A synthetic response or a transformed multi-fetch response
                // has no unambiguous provider request. It can only supply text.
                guard received.toolCalls.isEmpty, error == nil else {
                    trace?.fail(.tools, .unregistered)
                    throw error ?? StoryModelTransportError.unsupportedTools
                }
                let plan = try StoryTurnToolPolicy(original: original, final: original, native: native, registered: [], trace: trace)
                decision = try plan.resolve(received, restored: true, trace: trace)
                continuation = nil
            }
            try Task.checkCancellation()
            trace?.step(.output)
            let parsed = decision.outcome
            let wireCalls = parsed.toolCalls.map { ["id": $0.id, "name": $0.name, "arguments": $0.arguments] }
            let arguments = StoryTavernBrowserRuntime.payload([
                "id": id, "sequence": sequence, "text": parsed.text,
                "calls": wireCalls, "native": Array(native), "formatted": Array(decision.formatted)
            ] as [String: Any])
            return (decision, continuation, arguments)
        }
    }

    private func finishProcessedReply(_ dict: [String: Any]) {
        guard let id = dict["turnReqId"] as? String,
              let ctx = activeVirtualRequestContext, ctx.turnReqID == id,
              var entry = activeVirtualTurns[id], !entry.completing,
              let parsed = entry.verifiedReply else { return }
        let expected = parsed.toolCalls.filter { !ctx.nativeToolNames.contains($0.name) }
        let native = parsed.toolCalls.filter { ctx.nativeToolNames.contains($0.name) }
        guard dict["sequence"] as? Int == entry.stream.sequence,
              expected.allSatisfy({ ctx.scriptToolNames.contains($0.name) || entry.formatOnly.contains($0.name) }),
              let handled = dict["handled"] as? [String], handled == expected.map(\.id),
              let text = dict["text"] as? String, !native.isEmpty || StoryVirtualResponseParser.hasVisibleAnswer(text) else {
            ctx.trace?.fail(.output, .outputFailed)
            abortVirtualTurn(id, error: StoryModelTransportError.unsupportedTools)
            return
        }
        if !handled.isEmpty {
            StoryPluginExecutionLogCenter.shared.record(.init(sessionID: sessionID, pluginID: "browser-tools",
                pluginName: "扩展工具", phase: .toolCall, engine: .wkWebViewHost, status: .effective, toolCallsCount: handled.count))
        }
        if entry.stream.sequence > 0 { enqueuePreview(text, id: id, entry: &entry) }
        let result = StoryVirtualGenerationResult(
            text: text, rawCalls: native, reconciledBody: entry.continuationBody,
            nativeContinuationText: !native.isEmpty && ctx.configuration.runtime.protocolSettings.kind == .gemini
                ? parsed.text : nil
        )
        completeAfterPreviews(.success(result), id: id, entry: entry)
    }

    private func handleVirtualTurnError(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              activeVirtualTurns[turnReqID] != nil else { return }
        if dict["aborted"] as? Bool == true {
            abortVirtualTurn(turnReqID, error: CancellationError())
            return
        }
        // Plugin exceptions may contain endpoint details or raw response data.
        let upstreamError = activeVirtualRequestContext?.lastUpstreamError
        if upstreamError == nil {
            if dict["stage"] as? String == "output" {
                activeVirtualRequestContext?.trace?.fail(.output, .outputFailed, script: projection?.issue)
            } else if activeVirtualRequestContext?.attemptCount == 0 {
                activeVirtualRequestContext?.trace?.fail(.handoff, .scriptFailure,
                                                         script: projection?.issue ?? .init(.handoff))
            }
        }
        abortVirtualTurn(turnReqID, error: upstreamError ?? StoryModelTransportError.network)
    }

    // MARK: - JS Callback Helpers

    private func sendJSStreamHeaders(reqID: String, status: Int, contentType: String, retryAfter: String?) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let ct = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(contentType)
        let retry = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(retryAfter ?? "")
        runScriptIgnoringResult("window.__stVirtualStreamHeaders && window.__stVirtualStreamHeaders(\(r), \(status), \(ct), \(retry));")
    }

    private func sendJSStreamChunk(reqID: String, base64Chunk: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let b = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(base64Chunk)
        runScriptIgnoringResult("window.__stVirtualStreamChunk && window.__stVirtualStreamChunk(\(r), \(b));")
    }

    private func sendJSStreamEnd(reqID: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        runScriptIgnoringResult("window.__stVirtualStreamEnd && window.__stVirtualStreamEnd(\(r));")
    }

    private func sendJSStreamError(reqID: String, message: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let m = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(message)
        runScriptIgnoringResult("window.__stVirtualStreamError && window.__stVirtualStreamError(\(r), \(m));")
    }

    private func sendJSExternalResponse(reqID: String, status: Int, headers: [String: String], bodyBase64: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let hdrData = (try? JSONSerialization.data(withJSONObject: headers)) ?? Data("{}".utf8)
        let hdrJSON = String(data: hdrData, encoding: .utf8) ?? "{}"
        let b = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(bodyBase64)
        runScriptIgnoringResult("window.__stVirtualExtResponse && window.__stVirtualExtResponse(\(r), \(status), \(hdrJSON), \(b));")
    }

    private func sendJSExternalError(reqID: String, message: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let m = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(message)
        runScriptIgnoringResult("window.__stVirtualExtError && window.__stVirtualExtError(\(r), \(m));")
    }

    private func resolveHostCallRaw(callId: String, rawJSON: String, error: String?) async {
        guard !tornDown, !Task.isCancelled, callId.hasPrefix(pageID + ":") else { return }
        let cLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(callId)
        let eLiteral = error.map { StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral($0) } ?? "null"
        _ = try? await webView.evaluateJavaScript("window.__stResolveHostCall && window.__stResolveHostCall(\(cLiteral), \(rawJSON), \(eLiteral)); void 0;")
    }

    private func taskTransport(_ configuration: StoryModelConfiguration, callID: String,
                               source: StoryHostModelApproval.Source) -> StoryModelTransport {
        let participant = projectedSpeaker.map(StoryHostModelApproval.Participant.init)
        let presetID = activePreset?.summary.id
        return StoryHostModelApproval.transport(configuration: configuration, sessionID: sessionID,
                                                 interactive: isInteractivePresented, recheckBinding: { [weak self] in
            guard let self else { throw StoryHostGenerationRequest.Failure.target }
            if case let .template(task, scope) = source {
                try await StoryHostModelApproval.recheckTemplate(task, scope: scope, presetID: presetID,
                    sessionID: self.sessionID, service: self.activeService, approved: configuration, automatic: true)
            }
            // Legacy calls may omit a model assertion, but still belong to
            // the document and participants the user reviewed.
            guard !self.tornDown, callID.hasPrefix(self.pageID + ":"), self.activePreset?.summary.id == presetID,
                  self.projectedSpeaker.map(StoryHostModelApproval.Participant.init) == participant else {
                throw StoryHostGenerationRequest.Failure.target
            }
            guard case let .raw(request) = source else { return }
            try request.recheckBinding(
                approved: configuration, current: self.generationModel(for: request),
                allowCustomEndpoint: self.externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
            )
        }) { [weak self] text, streaming in
            await self?.taskProgress(callID, text: text, streaming: streaming)
        }
    }

    private func taskProgress(_ callID: String, text: String, streaming: Bool) {
        guard !Task.isCancelled, !tornDown, callID.hasPrefix(pageID + ":") else { return }
        let args = StoryTavernBrowserRuntime.payload([callID, text, streaming] as [Any])
        runScriptIgnoringResult("window.__yjTaskProgress?.(...\(args));")
    }

    private func runNativeTemplate(id: String, scope: String, callID: String) async {
        guard workspace == nil, let service = activeService, StoryCustomScheduledTaskStore.isMasterEnabled(),
              let task = StoryTavernBrowserRuntime.task(id, scope: scope, preset: activePreset, sessionID: sessionID),
              !task.disabled, !task.usesBrowserHost, !task.scaffold.isEmpty,
              task.automaticModelCallsAllowed else {
            await resolveHostCallRaw(callId: callID, rawJSON: "null", error: "任务不可用或未获模型授权")
            return
        }
        do {
            let output: [String: String]
            let config = try StoryTavernBrowserRuntime.approvedProfile(for: task, automatic: true)
            let transport = taskTransport(config, callID: callID, source: .template(task, scope: scope))
            if scope == "preset" {
                output = try await service.runStoryPresetScheduledTask(sessionID: sessionID, taskID: id,
                                                                         presetID: activePreset?.summary.id, transport: transport)
            } else {
                output = try await service.runStoryCustomScheduledTask(sessionID: sessionID, task: task, transport: transport)
            }
            try Task.checkCancellation()
            guard workspace == nil, callID.hasPrefix(pageID + ":") else { return }
            let latestVariables = try await service.storyTavernVariables(sessionID: sessionID)
            try Task.checkCancellation()
            guard workspace == nil, callID.hasPrefix(pageID + ":") else { return }
            activeVariables = latestVariables
            let rows = StoryTavernBrowserRuntime.payload(output)
            await resolveHostCallRaw(callId: callID, rawJSON: rows, error: nil)
        } catch {
            await resolveHostCallRaw(callId: callID, rawJSON: "null", error: StoryAuxiliaryModelFailure.safeMessage(for: error))
        }
    }

    private static func boundModel(for session: StorySession?) throws -> StoryModelConfiguration? {
        if let id = session?.speakerProfileID { return try StoryModelVault.loadConfiguration(forProfileID: id) }
        return try StoryModelVault.load()
    }

    private var acceptsAgentRequest: Bool {
        !tornDown && isPageLoaded && isInteractivePresented && !webView.isHidden &&
        activeService != nil && projectedSpeaker != nil &&
        projection == nil && eligibility.requestID == nil && commandGenerationID == nil && commandCall == nil &&
        activeVirtualRequestContext == nil && activeVirtualTurns.isEmpty && !collectingHookWrites &&
        pendingPhaseID == nil && inFlightBootTask == nil && !rewinding
    }

    private func cancelStandaloneAgent() {
        agentContinuation = nil
        guard let call = agentCallID else { return }
        agentCallID = nil
        if let id = serviceOperations[call] { pageOperations[id]?.cancel() }
        let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(call)
        runScriptIgnoringResult("window.__stResolveHostCall?.(\(literal),null,'AbortError');")
    }

    private func handleAgentRequest(callID: String, body: String) async {
        let trace = StoryRequestTrace()
        do {
            guard acceptsAgentRequest, agentCallID == callID,
                  let config = try Self.boundModel(for: projectedSpeaker) else { throw StoryHostGenerationRequest.Failure.target }
            let allowEndpoint = externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
            trace.step(.adapt, kind: config.runtime.protocolSettings.kind)
            let request = try StoryHostAgentRequest(payload: Data(body.utf8), configuration: config,
                                                    allowCustomEndpoint: allowEndpoint, previous: agentContinuation)
            try await StoryHostModelApproval.confirm(.script, configuration: config, body: request.body,
                                                     sessionID: sessionID, interactive: true)
            try Task.checkCancellation()
            guard acceptsAgentRequest, agentCallID == callID, try request.matches(Self.boundModel(for: projectedSpeaker)),
                  !allowEndpoint || StoryPluginBridgeSettings.allowsExternalNetwork() else { throw CancellationError() }
            let result = try await StoryRequestTrace.$current.withValue(trace) {
                try await request.sendAfterReview()
            }
            try Task.checkCancellation()
            guard acceptsAgentRequest, agentCallID == callID, try request.matches(Self.boundModel(for: projectedSpeaker)),
                  !allowEndpoint || StoryPluginBridgeSettings.allowsExternalNetwork() else { throw CancellationError() }
            if (200..<300).contains(result.status) {
                StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: .script, trace: trace)
            } else {
                StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .script,
                    error: StoryModelTransportError.http(result.status), trace: trace)
            }
            agentContinuation = result.continuation
            // Resolving the promise may immediately post a tool result for the
            // next independently reviewed exchange.
            agentCallID = nil
            await resolveHostCallRaw(callId: callID, rawJSON: result.json, error: nil)
        } catch {
            guard !Task.isCancelled, agentCallID == callID else { return }
            agentCallID = nil
            if error is CancellationError {
                StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .script, trace: trace)
            } else {
                StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .script, error: error, trace: trace)
            }
            let detail = error is CancellationError ? "AbortError"
                : (error as? StoryHostGenerationRequest.Failure)?.errorDescription ?? trace.evidence(for: error).code.message
            await resolveHostCallRaw(callId: callID, rawJSON: "null", error: detail)
        }
    }

    private func settingsForPage(_ preset: StoryPresetVersion, session: StorySession, modelName: String?) -> String {
        let selected = try? Self.boundModel(for: session)
        let limits = workspace?.tokenLimits ?? (try? StoryTavernTokenLimits(runtime: selected?.runtime ?? .init(), preset: preset))
        return StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(
            preset, modelName: modelName ?? selected?.model, limits: limits, runtime: selected?.runtime,
            modelBinding: StoryHostGenerationRequest.modelBinding(for: selected)
        )
    }

    private func generationModel(for request: StoryHostGenerationRequest) throws -> StoryModelConfiguration {
        if request.taskID.isEmpty {
            guard !request.checksBinding || projectedSpeaker != nil,
                  let selected = try Self.boundModel(for: projectedSpeaker) else {
                throw StoryTavernBrowserRuntime.ConfigurationError.unavailable
            }
            return selected
        }
        guard StoryCustomScheduledTaskStore.isMasterEnabled(),
              let task = StoryTavernBrowserRuntime.task(request.taskID, scope: request.scope,
                                                       preset: activePreset, sessionID: sessionID),
              !request.checksBinding || task.automaticModelCallsAllowed else {
            throw StoryTavernBrowserRuntime.ConfigurationError.unavailable
        }
        return try StoryTavernBrowserRuntime.approvedProfile(for: task, automatic: true)
    }

    private func handleGenerateRaw(callId: String, message: [String: Any]) async {
        guard let service = activeService else {
            await resolveHostCallRaw(callId: callId, rawJSON: "null", error: "故事服务未就绪")
            return
        }
        do {
            let request = try StoryHostGenerationRequest(message)
            let config = try generationModel(for: request)
            let reply = try await request.perform(
                service: service, sessionID: sessionID, transport: taskTransport(config, callID: callId, source: .raw(request)),
                allowCustomEndpoint: externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
            )
            try Task.checkCancellation()
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reply)
            await resolveHostCallRaw(callId: callId, rawJSON: literal, error: nil)
        } catch {
            guard !Task.isCancelled else { return }
            let safe = error is StoryTavernBrowserRuntime.ConfigurationError
                ? "当前模型不可用，请先检查本机模型绑定和任务授权。"
                : (error as? StoryHostGenerationRequest.Failure)?.errorDescription ?? StoryAuxiliaryModelFailure.safeMessage(for: error)
            await resolveHostCallRaw(callId: callId, rawJSON: "null", error: safe)
        }
    }

    private func handleCallGenericPopup(
        callId: String,
        title: String,
        message: String,
        kindRaw: String,
        defaultInput: String,
        okTitle: String,
        cancelTitle: String
    ) {
        let kind: StoryHostPopupRequest.Kind = {
            switch kindRaw.lowercased() {
            case "confirm", "2": return .confirm
            case "input", "3": return .input
            default: return .text
            }
        }()
        StoryHostPopupCenter.shared.enqueue(StoryHostPopupRequest(
            sessionID: sessionID,
            presentWhenInteractive: isInteractivePresented,
            title: title,
            message: message,
            kind: kind,
            defaultInput: defaultInput,
            okTitle: okTitle,
            cancelTitle: cancelTitle
        ) { [weak self] accepted, inputText in
            guard let self, !callId.isEmpty else { return }
            Task { @MainActor in
                if kind == .input {
                    let resultJSON = accepted
                        ? StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(inputText ?? "")
                        : "null"
                    await self.resolveHostCallRaw(callId: callId, rawJSON: resultJSON, error: nil)
                } else {
                    await self.resolveHostCallRaw(callId: callId, rawJSON: accepted ? "1" : "0", error: nil)
                }
            }
        })
    }

    private func handleLoadPreset(name: String) -> Bool {
        guard !rewinding, workspace?.isSealed != true, activeService != nil,
              loadedScriptRevision == scriptRevision, let session = projectedSpeaker, session.id == sessionID,
              let catalog = try? JSONDecoder().decode([StoryPresetSummary].self, from: Data(allPresetsPayloadJSON.utf8)),
              let target = StoryPresetSwitchRequest.resolve(name, in: catalog) else { return false }
        let source = hasRealPreset ? activePreset?.summary.id : nil
        let request = StoryPresetSwitchRequest(sessionID: sessionID, sessionPresetID: session.presetID,
                                               sourceID: source, target: target)
        guard request.isCurrent() else { return false }
        if source == target.id { return activePreset?.summary == target }
        // An unhooked turn may still be using the committed page's state.
        // Do not let an unrelated timer interrupt or switch that turn.
        guard workspace != nil || (commandGenerationID == nil && eligibility.requestID == nil) else { return false }
        guard StoryPresetSwitchCenter.shared.propose(
            request, automatic: !isInteractivePresented && commandCall == nil, stopping: workspace != nil
        ) else { return false }
        workspace?.cancel()
        if let context = activeVirtualRequestContext {
            abortVirtualTurn(context.turnReqID, error: StoryGenerationError.browserUnavailable)
        }
        return false
    }

    // MARK: - WKUIDelegate (Interactive Popups / Alerts / Prompts)

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    // Use the async WKUIDelegate witnesses so the imported completion block's
    // actor annotation cannot change whether WebKit sees an optional method.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await dialog(webView, frame, .text, title: "插件提示", message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let result = await dialog(webView, frame, .confirm, title: "请确认", message: message)
        return result.accepted
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let result = await dialog(webView, frame, .input, title: "请输入", message: prompt,
                                  defaultInput: defaultText ?? "")
        return result.accepted ? result.input : nil
    }

    private func dialog(_ view: WKWebView, _ frame: WKFrameInfo, _ kind: StoryHostPopupRequest.Kind,
                        title: String, message: String, defaultInput: String = "") async
        -> (accepted: Bool, input: String?) {
        guard frame.isMainFrame, view === webView, !tornDown else { return (false, nil) }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: (false, nil)); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: id, sessionID: sessionID, presentWhenInteractive: isInteractivePresented,
                    title: title, message: message, kind: kind, defaultInput: defaultInput,
                    okTitle: kind == .text ? "好" : "确定", cancelTitle: "取消"
                ) { accepted, input in
                    continuation.resume(returning: (accepted, input))
                })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(id) }
        }
    }

    // MARK: - State Sync Helpers

    private func applyReplaceVariables(_ rawVars: [String: Any]) {
        var normalized: [String: String] = [:]
        for (key, value) in rawVars {
            if let text = value as? String {
                normalized[key] = text
            } else if let number = value as? NSNumber {
                normalized[key] = number.stringValue
            } else if JSONSerialization.isValidJSONObject(value),
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let json = String(data: data, encoding: .utf8) {
                normalized[key] = json
            }
        }
        if normalized != activeVariables {
            variableChangeCount += abs(normalized.count - activeVariables.count) + 1
            activeVariables = normalized
            didMutateVariables = true
        }
    }

    private func applySyncPresetEntries(order: [[String: Any]], prompts: [[String: Any]],
                                        extensionChanges: Any? = nil, receipt: String? = nil) {
        guard hasRealPreset, let original = activePreset else { return }
        guard let version = try? StoryTavernPresetWrite.applying(to: original, order: order, prompts: prompts,
                                                               extensionChanges: extensionChanges) else {
            refuseHookEdit(["callId": receipt ?? ""], reason: StoryPresetStorageError.protectedExtensionEdit.localizedDescription)
            return
        }
        let changed = version != original
        if changed {
            if rewinding {
                refuseHookEdit(["callId": receipt ?? ""], reason: StoryTavernBrowserRuntime.issue("rewind"))
                return
            }
            activePreset = version
            didMutatePreset = true
            presetChangeCount += 1
        }
        guard changed || receipt != nil else { return }
        guard commitImmediately else {
            // A hook must return before its changes can be committed.
            if let receipt {
                startPageOperation { host in
                    await host.resolveHostCallRaw(callId: receipt, rawJSON: StoryTavernPresetWrite.deferred, error: nil)
                }
            }
            return
        }
        guard let service = activeService else { return }
        let edited = version
        enqueueSave { [weak self] in
            guard let self else { return }
            do {
                let saved = try await StoryTavernPresetWrite.persist(edited, replacing: original, service: service)
                guard !Task.isCancelled, !self.tornDown else { return }
                if self.activePreset == edited { self.activePreset = saved }
                if let receipt {
                    await self.resolveHostCallRaw(callId: receipt, rawJSON: StoryTavernPresetWrite.committed, error: nil)
                }
            } catch {
                guard !Task.isCancelled, !self.tornDown else { return }
                if self.activePreset == edited { self.activePreset = original }
                self.loadedFingerprint = nil
                self.interactiveNoticeHandler?(StoryTavernPresetWrite.failure)
                if let receipt {
                    await self.resolveHostCallRaw(callId: receipt, rawJSON: "null", error: StoryTavernPresetWrite.failure)
                }
            }
        }
    }

    // MARK: - Static Utilities

    static func enabledPluginInputs(session: StorySession? = nil) -> [PluginInput] {
        pluginInputs(session: session, installations: StoryDeclarativePluginSettings.installationIDs)
    }

    nonisolated private static func pluginInputs(session: StorySession?, installations: [String: UUID],
                                                 installed: [StoryDeclarativePluginSpec] = StoryDeclarativePluginSettings.enabledPlugins()) -> [PluginInput] {
        var list: [PluginInput] = installed.compactMap { plugin in
            let trimmed = plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return nil }
            return PluginInput(
                id: plugin.id,
                name: plugin.name,
                source: trimmed,
                usesBrowserNetworkHook: StoryTavernPluginMapper.requiresBrowserNetworkHook(trimmed),
                installationID: installations[plugin.id]
            )
        }
        if let cardScripts = session?.speakerCard?.enabledHelperScripts {
            var occupied = Set(list.map(\.id))
            for script in cardScripts where script.enabled {
                let trimmed = script.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                list.append(PluginInput(
                    id: PluginInput.cardID(script.id, occupied: &occupied),
                    name: script.name,
                    source: trimmed,
                    usesBrowserNetworkHook: StoryTavernPluginMapper.requiresBrowserNetworkHook(trimmed),
                    helperScriptJSON: script.helperScriptJSON,
                    isCardScript: true
                ))
            }
        }
        return list
    }

    private static func serializeAllPresetsJSON(service: LibraryService) async -> String {
        let summaries = (try? await service.store.storyPresets()) ?? []
        let rows: [[String: Any]] = summaries.map { s in
            ["id": s.id, "name": s.name, "canSelect": s.canSelect]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    private static func resolveExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/proxy/") {
            let tail = String(trimmed.dropFirst("/proxy/".count))
            let decoded = tail.removingPercentEncoding ?? tail
            return URL(string: decoded)
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            if url.host == "localhost" && url.path.hasPrefix("/proxy/") {
                let tail = String(url.path.dropFirst("/proxy/".count))
                let decoded = tail.removingPercentEncoding ?? tail
                return URL(string: decoded)
            }
            return url
        }
        return nil
    }

    private static func emptyPresetPlaceholder() -> StoryPresetVersion {
        StoryPresetVersion(
            summary: StoryPresetSummary(id: "persistent-st-host", name: "Default", canSelect: false),
            entries: [],
            issues: [],
            parameters: [:],
            ignoredFields: [],
            regexRules: []
        )
    }

    private static func resolvedUserName(session: StorySession) -> String {
        let trimmed = session.playerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "User" : trimmed
    }

    private static func resolvedCharName(session: StorySession) -> String {
        let trimmed = session.characterName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Character" : trimmed
    }

    nonisolated private static func sharedQuickReplies(_ session: StorySession) -> Data {
        (try? StoryQuickReplySharing.catalog(for: session, library: StoryQuickActionSettings.loadAll())) ?? Data("[]".utf8)
    }

    private struct HostSettings: Sendable, Equatable {
        let installations: [String: UUID]
        let extras: String
        let master: Bool
        let tools: Bool
        let network: Bool

        @MainActor init() {
            installations = StoryDeclarativePluginSettings.installationIDs
            extras = StoryTavernExtrasConnection.shared.current?.id.uuidString ?? ""
            master = StoryCustomScheduledTaskStore.isMasterEnabled()
            tools = StoryTavernToolModeSettings.isEnabled()
            network = StoryPluginBridgeSettings.allowsExternalNetwork()
        }
    }

    private struct PageInputs: Sendable {
        let plugins: [PluginInput]
        let tasks: [StoryPresetScheduledTask]
        let hearing: String?
        let fingerprint: String
    }

    nonisolated private static func installedScriptsMatch(_ plugins: [PluginInput], session: StorySession,
                                                          settings: HostSettings) async -> Bool {
        pluginInputs(session: session, installations: settings.installations) == plugins
    }

    // One read of the enabled set for both the boot check and the plugin
    // buttons. Neither script file I/O nor preferences decoding needs WebKit.
    nonisolated private static func bootPreferences(_ plugins: [PluginInput], session: StorySession,
                                                    settings: HostSettings) async -> (page: StoryPluginWebStorageStore.Page, buttons: String)? {
        let installed = StoryDeclarativePluginSettings.enabledPlugins()
        guard pluginInputs(session: session, installations: settings.installations, installed: installed) == plugins else { return nil }
        let metadata = StoryDeclarativePluginSettings.loadMetadataMap()
        let buttons = installed.flatMap { metadata[$0.id]?.scriptButtons ?? [] }
        var page = StoryPluginWebStorageStore.Page()
        page.load()
        let encoded = (try? JSONEncoder().encode(buttons)) ?? Data("[]".utf8)
        return (page, String(decoding: encoded, as: UTF8.self))
    }

    // File reads, plugin analysis and hashing are independent of WebKit.
    // Recheck the captured installation and model connection on return.
    nonisolated private static func pageInputs(_ session: StorySession, preset: StoryPresetVersion?,
                                               turns: [StoryTurn], settings: HostSettings) async -> PageInputs {
        let plugins = pluginInputs(session: session, installations: settings.installations)
        let entries = StoryTavernHostPlan.entries(preset: preset, sessionID: session.id)
        let tasks = settings.master ? entries.filter(\.autoRuns).map(\.task) : []
        let hearing = StoryTavernChatProjection.scopeKey(session: session, turns: turns)
        let fingerprint = hostDigest(session, preset: preset, entries: entries, plugins: plugins,
                                     allowExternalNet: settings.network, hearingScope: hearing, settings: settings)
        return .init(plugins: plugins, tasks: tasks, hearing: hearing, fingerprint: fingerprint)
    }

    private static func makeFingerprint(
        session: StorySession,
        preset: StoryPresetVersion?,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        allowExternalNet: Bool,
        hearingScope: String?
    ) -> String {
        hostDigest(session, preset: preset, entries: StoryTavernHostPlan.entries(preset: preset, sessionID: session.id),
                   plugins: plugins, allowExternalNet: allowExternalNet, hearingScope: hearingScope, settings: HostSettings())
    }

    nonisolated private static func hostDigest(_ session: StorySession, preset: StoryPresetVersion?,
        entries: [StoryTavernHostPlan.TaskEntry], plugins: [PluginInput], allowExternalNet: Bool,
        hearingScope: String?, settings: HostSettings) -> String {
        func digest(_ text: String) -> String {
            Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // A panel can invoke a manual task after another editor changes its template or profile.
        let taskSig = Data(SHA256.hash(data: (try? encoder.encode(entries)) ?? Data())).base64EncodedString()
        let hostSig = [preset?.toolBindingsJSON, preset?.spresetJSON, preset?.helperVariablesJSON]
            .compactMap { $0 }.map(digest).joined(separator: ",")
        let pluginSig = plugins.map { plugin in
            let revision = plugin.installationID?.uuidString ?? ""
            return "\(plugin.isCardScript):\(plugin.id):\(digest(plugin.source)):\(digest(plugin.helperScriptJSON ?? "")):\(revision)"
        }.joined(separator: ",")
        let cast = session.profile?.cast
        let activeCast = (cast?.presentMembers ?? []).map { [$0.id.uuidString, $0.card.promptName] }
        let identity = digest(StoryTavernBrowserRuntime.payload([
            session.playerName, session.characterName, session.speakerID?.uuidString ?? "", hearingScope ?? "",
            settings.extras,
            Data(SHA256.hash(data: sharedQuickReplies(session))).base64EncodedString(),
            StoryCardExtensionAccess(session: session)?.fingerprint ?? "",
            cast?.activePersona?.id.uuidString ?? "", session.speakerCard?.sourceID ?? "", activeCast
        ] as [Any]))
        let regexes = [preset?.activePresetRegexRules ?? [], session.speakerCard?.regexRules ?? []]
        let regexSig = Data(SHA256.hash(data: (try? encoder.encode(regexes)) ?? Data())).base64EncodedString()
        return "\(preset?.summary.id ?? "nil")|\(identity)|\(taskSig)|\(hostSig)|\(pluginSig)|regex:\(regexSig)|ext:\(allowExternalNet)|tasks:\(settings.master)|tools:\(settings.tools)"
    }

    // MARK: - Persistent ST-Host HTML Builder

    private func makePersistentHostHTML(
        catalogPayload: String,
        initialButtonsPayload: String,
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) -> String {
        let masterTasksEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let name1 = Self.resolvedUserName(session: session)
        let name2 = Self.resolvedCharName(session: session)
        let savedState = workspace?.scriptState ?? StoryTavernScriptState.load(sessionID)
        let tasksPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeTasksForJS(
            preset, sessionID: sessionID, allowTaskBodies: masterTasksEnabled, scriptState: savedState,
            helperPage: helperGzipPage, sources: scriptSources
        )
        let oaiSettingsPayload = settingsForPage(preset, session: session, modelName: modelName)
        let hiddenModelControls = StoryTaskJSWebViewRepresentable.Coordinator.hiddenModelControlsHTML(modelName: modelName)
        let chatPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeChatForJS(
            turns: StoryTavernChatProjection.heardIncludingOpening(turns, session: session), name1: name1, name2: name2
        )
        let variablesPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeVariablesForJS(variables)
        let savedProfilesPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeSavedProfilesForJS()
        let persistedStoragePayload = rewinding ? "{}" : StoryTavernBrowserRuntime.payload(preferencePage.storage)
        let persistedExtSettingsPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializePersistedExtensionSettingsForJS(
            preferencePage.settings, rewindSessionID: rewinding ? sessionID : nil
        )
        let globalVarsPayload: String = {
            let g = workingGlobals
            guard let data = try? JSONSerialization.data(withJSONObject: g),
                  let str = String(data: data, encoding: .utf8) else { return "{}" }
            return str
        }()
        let presetNameJSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(preset.summary.name)
        let name1JSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name1)
        let name2JSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name2)
        let jqShim = StoryTaskJSWebViewRepresentable.Coordinator.jQueryShimJS()
        let tasksEnabledLiteral = masterTasksEnabled ? "true" : "false"
        let allowExtLiteral = allowExternalNet ? "true" : "false"

        schemeHandler.bundles.removeAll()
        var bundleCSSTags = ""
        var scriptItems: [[String: Any]] = []
        for plugin in plugins {
            let card = plugin.isCardScript
            let bundle = card ? nil : StoryPluginBundleStorage.load(forPluginID: plugin.id)
            let scope = card ? "card" : "global"
            let digest = StoryPluginBundleStorage.pluginDigest(for: plugin.id)
            var item: [String: Any] = ["id": plugin.id, "name": plugin.name, "scope": scope]
            if StoryTavernLibrary.isLibrary(plugin.id) {
                guard let bundle, let library = bundle.library, library.id == plugin.id,
                      bundle.pluginID == plugin.id, bundle.files[bundle.entryPath] != nil,
                      let data = try? JSONEncoder().encode(library),
                      let descriptor = try? JSONSerialization.jsonObject(with: data) else {
                    // A missing bundle is never reinterpreted as a loose inline plugin.
                    item["library"] = [String: String]()
                    scriptItems.append(item)
                    continue
                }
                item["library"] = descriptor
            }
            if let metadata = plugin.helperScriptJSON ?? bundle?.helperScriptJSON {
                let helper = StoryTavernHostData.object(metadata)
                let scriptID = helper["id"] as? String ?? plugin.id
                // enabledPluginInputs has already applied the user's local switch.
                item["disabled"] = false
                item["helper"] = helper
                if card {
                    if let key = StoryTavernScriptState.cardKey(scriptID: scriptID, scope: projectedCardScope) {
                        item["savedData"] = savedState[key]
                    }
                } else {
                    item["savedData"] = savedState[StoryTavernBrowserRuntime.variableKey(preset: preset, scope: scope, id: scriptID)]
                }
            }
            if let manifest = bundle?.manifest, let encoded = try? JSONEncoder().encode(manifest) {
                item["manifest"] = try? JSONSerialization.jsonObject(with: encoded)
            }
            let mount = bundle.map { StoryTavernBundleMount($0) }
            if let path = bundle?.cssPath, let cssURL = mount?.address(path) {
                bundleCSSTags += "\n<link rel=\"stylesheet\" href=\"\(cssURL)\">"
            } else if let cssText = bundle?.cssText, !cssText.isEmpty {
                let safeCSS = cssText.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
                bundleCSSTags += "\n<style data-plugin-id=\"\(digest)\">\n\(safeCSS)\n</style>"
            }
            if let bundle, !bundle.files.isEmpty, let mount {
                // Upstream allows each lifecycle hook its own five seconds.
                // The native watchdog must not cut off that per-hook wait.
                if bundle.manifest?.hooks?["activate"] != nil { bootLifecycleTime += 5_000_000_000 }
                if !rewinding, let ticket = StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: plugin.id) {
                    item["lifecycleID"] = ticket.revision.uuidString
                    setupTickets[plugin.id] = ticket.revision
                    let allowance = UInt64(ticket.pending.count) * 5_000_000_000
                    if workspace == nil { bootLifecycleTime += allowance }
                    else { deferredLifecycleTime += allowance }
                }
                schemeHandler.bundles[digest] = bundle
                item["moduleURL"] = mount.address(bundle.entryPath)
                item["bundleRoot"] = mount.root
                item["manifestRoot"] = bundle.manifestRoot ?? ""
                item["folder"] = bundle.extensionFolder
                item["digest"] = digest
                item["missingAssets"] = bundle.missingAssetCount ?? 0
                item["paths"] = Array(bundle.files.keys)
                if let workers = bundle.workerPaths, !workers.isEmpty {
                    item["workerPaths"] = workers
                    item["workerAliases"] = bundle.workerAliases
                    item["workerSources"] = bundle.workerSources
                    if let links = bundle.workerImports, let encoded = try? JSONEncoder().encode(links) {
                        item["workerImports"] = try? JSONSerialization.jsonObject(with: encoded)
                    }
                }
                var templates: [String: String] = [:]
                for (path, data) in bundle.files where ["html", "htm", "hbs", "handlebars"].contains((path as NSString).pathExtension.lowercased()) {
                    templates[path] = String(data: data, encoding: .utf8)
                }
                item["templates"] = templates
            } else {
                let cleaned = StoryTaskJSWebViewRepresentable.Coordinator.stripTaskJSTag(from: plugin.source)
                let rewritten = StoryTaskJSWebViewRepresentable.Coordinator.rewriteRelativeImports(in: cleaned)
                item["source"] = rewritten
                if let helper = item["helper"] as? [String: Any] {
                    item["gzipToken"] = helperGzipPage.register(
                        id: plugin.id, source: rewritten, original: plugin.source,
                        helperID: helper["id"] as? String ?? plugin.id,
                        metadata: bundle?.helperScriptJSON,
                        card: card ? session : nil, cardScope: projectedCardScope, rewinding: rewinding
                    )
                }
            }
            scriptItems.append(item)
        }
        let scriptsArrayJSON = StoryTavernBrowserRuntime.payload(scriptItems)
        let shared = Self.sharedQuickReplies(session)
        hasSharedQuickReplies = shared != Data("[]".utf8)
        let runtimeConfig = StoryTavernBrowserRuntime.configuration(
            preset: preset, sessionID: sessionID, automatic: true, scriptState: savedState, rewinding: rewinding,
            deferSetup: workspace != nil, quickReplies: shared
        )
        let metadataPayload = StoryTavernBrowserRuntime.payload(metadataPage.projection)
        let initialPendingPayload = rewinding ? pendingUserJSON() : "[]"
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          \(StoryTavernBrowserRuntime.networkPolicy(allowExternal: allowExternalNet, hasBundles: !schemeHandler.bundles.isEmpty))
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">\(bundleCSSTags)
          <style>
            body {
              margin: 0;
              padding: 12px;
              font-family: -apple-system, BlinkMacSystemFont, sans-serif;
              background: #14161d;
              color: #eef1f8;
            }
            #xb-script-buttons-bar {
              display: flex;
              flex-wrap: wrap;
              gap: 8px;
              margin-bottom: 10px;
            }
            #xb-script-buttons-bar:empty { display: none; }
            .xb-script-btn {
              appearance: none;
              min-height: 44px;
              border: 1px solid rgba(130, 155, 255, 0.35);
              background: rgba(98, 125, 255, 0.18);
              color: #eef1f8;
              border-radius: 999px;
              padding: 6px 12px;
              font-size: 13px;
              font-weight: 600;
              cursor: pointer;
            }
            #extensions_settings, #extensions_settings2, #extensionsMenu {
              margin-top: 8px;
            }
            #extensionsMenu :where(.list-group-item.interactable) {
              min-height: 44px;
            }
          </style>
          <script>
          (function() {
            window.__stAllowExternalNet = \(allowExtLiteral);
            window.__stNativeFetch = typeof window.fetch === 'function' ? window.fetch.bind(window) : null;

            const persistedStorage = Object.assign({}, \(persistedStoragePayload));
            let lsFlushTimer = null;
            function flushPendingStorage() {
              if (lsFlushTimer===null) return;
              clearTimeout(lsFlushTimer);
              lsFlushTimer=null;
              postBridge({type:'syncWebStorage',items:persistedStorage});
            }
            function flushLS() {
              if (lsFlushTimer===null) lsFlushTimer=setTimeout(flushPendingStorage,0);
            }
            if (typeof window.addEventListener === 'function') window.addEventListener('pagehide', flushPendingStorage);
            if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
              document.addEventListener('visibilitychange', function() {
                if (document.visibilityState === 'hidden') flushPendingStorage();
              });
            }
            const safeStorage = {
              getItem: function(k) { return Object.prototype.hasOwnProperty.call(persistedStorage, String(k)) ? persistedStorage[String(k)] : null; },
              setItem: function(k, v) { persistedStorage[String(k)] = String(v); flushLS(); },
              removeItem: function(k) { delete persistedStorage[String(k)]; flushLS(); },
              clear: function() { Object.keys(persistedStorage).forEach(function(k) { delete persistedStorage[k]; }); flushLS(); },
              key: function(i) { const ks = Object.keys(persistedStorage); return ks[i] !== undefined ? ks[i] : null; },
              get length() { return Object.keys(persistedStorage).length; }
            };
            try {
              Object.defineProperty(window, 'localStorage', { configurable: true, enumerable: true, get: function() { return safeStorage; } });
            } catch (_) {}

            const hostPageID = "\(pageID)";
            function postBridge(payload) {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                window.webkit.messageHandlers.xbTaskBridge.postMessage({...payload, pageID:hostPageID});
              }
            }

            // Virtual Backend Stream & External Proxy Dispatchers
            const pendingStreams = {};
            let streamSerial = 0;
            const pendingExt = {};
            const abortControllersByTurn = {};
            const turnBySignal = new WeakMap();
            const turnHeader = 'X-YueJing-Virtual-Turn';
            // Only synchronous wrappers can inherit this scope. A delayed retry must carry
            // its original signal or virtual header, never borrow a different active turn.
            let dispatchingTurn = null;
            function ownerOfBackendRequest(input, init, signal) {
              const headers = new Headers((init && init.headers) || (input && input.headers) || {});
              const header = headers.get(turnHeader);
              const owner = signal && turnBySignal.get(signal);
              if (owner && header && owner !== header) return null;
              return owner || header || dispatchingTurn;
            }

            function fetchBodyText(body) {
              if (typeof body === 'string') return body;
              if (body instanceof Uint8Array || body instanceof ArrayBuffer) {
                return new TextDecoder('utf-8').decode(body);
              }
              if (body instanceof URLSearchParams) return body.toString();
              return null;
            }

            function b64ToUint8(b64) {
              const bin = atob(b64 || '');
              const arr = new Uint8Array(bin.length);
              for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
              return arr;
            }

            // A cancelled reader owns one backend request, not every retry or
            // sibling in this turn. Forget it before notifying the native task.
            function releaseStream(reqId, entry) {
              if (!entry || pendingStreams[reqId] !== entry) return false;
              delete pendingStreams[reqId];
              if (entry.signal && entry.onAbort) entry.signal.removeEventListener('abort', entry.onAbort);
              entry.queuedChunks.length = 0;
              return true;
            }

            function cancelStream(reqId, entry, fromReader) {
              if (!releaseStream(reqId, entry)) return;
              postBridge({type:'virtualBackendAbort', turnReqId:entry.turnReqId, reqId});
              // ReadableStream.cancel has already closed the consumer side.
              if (fromReader) return;
              const error = new DOMException('Aborted', 'AbortError');
              if (!entry.resolved) entry.reject(error);
              else if (entry.controller) entry.controller.error(error);
            }

            const responseReasons = {
              200:'OK',201:'Created',202:'Accepted',204:'No Content',205:'Reset Content',206:'Partial Content',
              304:'Not Modified',400:'Bad Request',401:'Unauthorized',402:'Payment Required',403:'Forbidden',
              404:'Not Found',405:'Method Not Allowed',408:'Request Timeout',409:'Conflict',413:'Payload Too Large',
              415:'Unsupported Media Type',422:'Unprocessable Entity',429:'Too Many Requests',
              500:'Internal Server Error',501:'Not Implemented',502:'Bad Gateway',503:'Service Unavailable',504:'Gateway Timeout'
            };
            const requestForResponse=new WeakMap();
            window.__stVirtualStreamHeaders = function(reqId, status, contentType, retryAfter) {
              const entry = pendingStreams[reqId];
              if (!entry || entry.resolved) return;
              runtime.recordHostStatus(entry.turnReqId,status);
              const headers = { 'Content-Type': contentType || 'application/json' };
              if (retryAfter) headers['Retry-After'] = retryAfter;
              const statusText = responseReasons[status] || '';
              if (status === 204 || status === 205 || status === 304) {
                releaseStream(reqId, entry);
                entry.resolve(new Response(null, { status, statusText, headers }));
                return;
              }
              if (status < 200 || status > 599) {
                window.__stVirtualStreamError(reqId, 'Invalid response status');
                return;
              }
              entry.resolved = true;
              const stream = new ReadableStream({
                start: function(controller) {
                  entry.controller = controller;
                  if (entry.queuedChunks.length > 0) {
                    entry.queuedChunks.forEach(function(c) { controller.enqueue(c); });
                    entry.queuedChunks = [];
                  }
                  if (entry.ended) {
                    try { controller.close(); } catch (_) {}
                    releaseStream(reqId, entry);
                  }
                },
                cancel: function() { cancelStream(reqId, entry, true); }
              });
              const response=new Response(stream, { status, statusText, headers });
              requestForResponse.set(response,reqId);
              entry.resolve(response);
            };

            window.__stVirtualStreamChunk = function(reqId, b64) {
              const entry = pendingStreams[reqId];
              if (!entry) return;
              const bytes = b64ToUint8(b64);
              if (entry.controller) {
                try { entry.controller.enqueue(bytes); } catch (_) {}
              } else {
                entry.queuedChunks.push(bytes);
              }
            };

            window.__stVirtualStreamEnd = function(reqId) {
              const entry = pendingStreams[reqId];
              if (!entry) return;
              entry.ended = true;
              if (entry.controller) {
                try { entry.controller.close(); } catch (_) {}
                releaseStream(reqId, entry);
              }
            };

            window.__stVirtualStreamError = function(reqId, message) {
              const entry = pendingStreams[reqId];
              if (!releaseStream(reqId, entry)) return;
              runtime.recordHostStatus(entry.turnReqId,0);
              const error = new Error(message || 'Network error');
              if (!entry.resolved) entry.reject(error);
              else if (entry.controller) entry.controller.error(error);
            };

            window.__stVirtualExtResponse = function(reqId, status, headers, b64) {
              const entry = pendingExt[reqId];
              if (!entry) return;
              delete pendingExt[reqId];
              const bytes = b64ToUint8(b64);
              entry.resolve(new Response(bytes, { status: status, headers: headers || {} }));
            };

            window.__stVirtualExtError = function(reqId, message) {
              const entry = pendingExt[reqId];
              if (!entry) return;
              delete pendingExt[reqId];
              entry.reject(new Error(message || 'External request failed'));
            };

            function isMainBackendURL(urlStr) {
              const u = String(urlStr || '').toLowerCase();
              return u.indexOf('/api/backends/chat-completions/generate') >= 0
                || u.indexOf('/api/backends/text-completions/generate') >= 0
                || u.indexOf('/api/backends/anthropic') >= 0
                || u.indexOf('/api/backends/google') >= 0;
            }

            let agentAbortController = null;
            function canStartAgent(url,input,init,signal) {
              const path='/api/backends/chat-completions/generate';
              if ((url!==path && url!=='https://localhost'+path) || dispatchingTurn ||
                  Object.keys(abortControllersByTurn).length || signal?.aborted || input?.signal?.aborted ||
                  turnBySignal.has(signal) || turnBySignal.has(input?.signal) ||
                  String(init?.method || input?.method || 'GET').toUpperCase()!=='POST') return false;
              for(const raw of [init?.headers,input?.headers]) {
                if(raw && [...new Headers(raw).keys()].some(key=>key!=='content-type' && key!=='accept'))return false;
              }
              return true;
            }
            async function requestAgentEnvelope(body,signal) {
              if(!canStartAgent('/api/backends/chat-completions/generate',null,{method:'POST'},signal))
                throw new DOMException('Aborted','AbortError');
              const data=JSON.parse(body);
              const modern=data?.tools!==undefined || data?.tool_choice!==undefined;
              const legacy=data?.functions!==undefined || data?.function_call!==undefined;
              if(!Array.isArray(data?.messages) || !data.messages.length || (data.n!==undefined && data.n!==1) ||
                 (data.stream!==undefined && typeof data.stream!=='boolean') || (modern && legacy) ||
                 (data.tools!==undefined && !Array.isArray(data.tools)) ||
                 (data.functions!==undefined && !Array.isArray(data.functions)))
                throw new Error('Expected one independent chat request with a single tool protocol');
              if(agentAbortController)throw new Error('A separate agent request is already active');
              const controller=agentAbortController=new AbortController();
              const cancel=()=>controller.abort();
              signal?.addEventListener('abort',cancel,{once:true});
              try {
                if(signal?.aborted)cancel();
                const reply=await nativePageCall({type:'agentToolRequest',body},undefined,controller.signal);
                if(controller.signal.aborted || Object.keys(abortControllersByTurn).length)
                  throw new DOMException('Aborted','AbortError');
                return reply;
              } finally {
                signal?.removeEventListener('abort',cancel);
                if(agentAbortController===controller)agentAbortController=null;
              }
            }

            async function fetchAgent(body,signal) {
              const reply=await requestAgentEnvelope(body,signal);
              const data=JSON.parse(body);
              const status=reply.status, headers={'Content-Type':'application/json'};
              if(reply.retryAfter)headers['Retry-After']=reply.retryAfter;
              let result=[204,205,304].includes(status)?null:JSON.stringify(reply.body);
              if(data.stream && status>=200 && status<300 && result!==null) {
                // Only a sanitized, complete invocation can leave native
                // validation. The caller still owns execution and retries.
                const [choice]=reply.body.choices, delta={...choice.message};
                if(Array.isArray(delta.tool_calls))delta.tool_calls=delta.tool_calls.map((call,index)=>({...call,index}));
                const event={choices:[{index:0,delta,finish_reason:choice.finish_reason}]};
                result='data: '+JSON.stringify(event)+'\\n\\ndata: [DONE]\\n\\n';
                headers['Content-Type']='text/event-stream';
              }
              return new Response(result,{status,statusText:responseReasons[status] || '',headers});
            }

            // Request and URL resolve relative paths against the current document.
            // Keep virtual ST requests local and leave ://bundle/ assets intact.
            function residentRequestAddress(rawAddress) {
              return window.location?.protocol==='yuejing-st:' && window.location.host==='localhost'
                ? rawAddress.replace(/^yuejing-st:\\/\\/localhost(?=\\/)/i,'') : rawAddress;
            }

            window.__stOrigFetch = async function(input, init) {
              const service=window.__yjServiceFetch?.(input,init);
              if (service) return service;
              const urlStr = residentRequestAddress(typeof input === 'string' ? input : String(input?.url || input?.href || ''));
              const lower = urlStr.toLowerCase();
              const local = window.__yjAssetResponse?.(urlStr,init?.method || input?.method || 'GET');
              if (local) return local;
              const localHead=lower.replace(/^(?:https:\\/\\/localhost(?::443)?|http:\\/\\/localhost(?::80)?)(?=\\/)/,'')
                .replace(/^(?:\\.\\/)+/,'');
              if (/^(?:yuejing-st:|\\/?scripts\\/extensions\\/|\\/[a-f0-9]{64}\\/)/.test(localHead)) {
                return new Response('', {status:404});
              }
              if (lower.indexOf('/csrf-token') >= 0) {
                return new Response(JSON.stringify({ token: 'st-virtual-csrf' }), {
                  status: 200,
                  headers: { 'Content-Type': 'application/json' }
                });
              }
              if (isMainBackendURL(urlStr)) {
                const reqId = 'vreq_' + Date.now() + '_' + (++streamSerial) + '_' + Math.random().toString(36).slice(2, 8);
                const signal = (init && init.signal) || (input && input.signal);
                const turnReqId = ownerOfBackendRequest(input, init, signal);
                const turn = abortControllersByTurn[turnReqId];
                const independent = !turnReqId && canStartAgent(urlStr,input,init,signal);
                let bodyText = fetchBodyText(init && init.body);
                if (bodyText == null && input && typeof input.clone === 'function') {
                  try { bodyText = await input.clone().text(); } catch (_) {}
                }
                if (independent && canStartAgent(urlStr,input,init,signal)) return fetchAgent(bodyText,signal);
                if (!turn || abortControllersByTurn[turnReqId] !== turn || turn.signal.aborted || (signal && signal.aborted)) {
                  throw new DOMException('Aborted', 'AbortError');
                }
                return new Promise(function(resolve, reject) {
                  const entry = pendingStreams[reqId] = {
                    turnReqId: turnReqId,
                    resolve: resolve,
                    reject: reject,
                    resolved: false,
                    controller: null,
                    queuedChunks: [],
                    ended: false,
                    signal: signal
                  };
                  if (signal) {
                    entry.onAbort = () => cancelStream(reqId, entry, false);
                    signal.addEventListener('abort', entry.onAbort, { once: true });
                  }
                  const reply=outputTurn?.id===turnReqId?outputTurn.reply:null;
                  postBridge({ type: 'virtualBackendFetch', turnReqId: turnReqId, reqId: reqId, body: bodyText ?? '{}',
                    registered:reply?Array.from(reply.tools.keys()):[],
                    conflicts:reply?Array.from(reply.conflicts):[],wrappers:reply?Array.from(reply.wrappers):[] });
                });
              }
              if (lower.indexOf('/proxy/') >= 0 || lower.indexOf('http://') === 0 || lower.indexOf('https://') === 0) {
                if (!window.__stAllowExternalNet) {
                  return Promise.reject(new Error('插件外部联网已在设置中关闭'));
                }
                const reqId = 'ext_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
                const method = (init && init.method) ? String(init.method).toUpperCase() : 'GET';
                const hdrs = {};
                if (init && init.headers) {
                  if (typeof init.headers.forEach === 'function') {
                    init.headers.forEach(function(v, k) { hdrs[k] = String(v); });
                  } else if (typeof init.headers === 'object') {
                    Object.keys(init.headers).forEach(function(k) { hdrs[k] = String(init.headers[k]); });
                  }
                }
                const bodyStr = (init && init.body != null) ? (fetchBodyText(init.body) ?? String(init.body)) : null;
                return new Promise(function(resolve, reject) {
                  delete hdrs[turnHeader];
                  Object.keys(hdrs).forEach(k => { if (k.toLowerCase() === turnHeader.toLowerCase()) delete hdrs[k]; });
                  pendingExt[reqId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'virtualExternalFetch', reqId: reqId, url: urlStr, method: method, headers: hdrs, body: bodyStr });
                });
              }
              if (window.__stNativeFetch) {
                return window.__stNativeFetch(input, init);
              }
              return Promise.reject(new Error('Unsupported fetch endpoint: ' + urlStr));
            };
            window.fetch = window.__stOrigFetch;


            \(jqShim)
            let presetName = \(presetNameJSON);
            const boundPresetName = presetName;
            const initialTasks = \(tasksPayload);
            let initialOAISettings = \(oaiSettingsPayload);
            let initialPresetsList = \(allPresetsPayloadJSON);
            let initialChat = \(chatPayload);
            let userName1 = \(name1JSON);
            let charName2 = \(name2JSON);
            let rawVariables = \(variablesPayload);
            let rawGlobalVariables = \(globalVarsPayload);
            function hydrateVal(v) {
              if (typeof v !== 'string') return v;
              const t = v.trim();
              if ((t.startsWith('{') && t.endsWith('}')) || (t.startsWith('[') && t.endsWith(']'))) {
                try { return JSON.parse(t); } catch (_) { return v; }
              }
              return v;
            }
            function hydrateDict(raw) {
              const out = {};
              if (raw && typeof raw === 'object') {
                Object.keys(raw).forEach(function(k) { out[k] = hydrateVal(raw[k]); });
              }
              return out;
            }
            function serializeDict(dict) {
              const out = {};
              if (dict && typeof dict === 'object') {
                Object.keys(dict).forEach(function(k) {
                  const v = dict[k];
                  out[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                });
              }
              return out;
            }
            let currentVariables = hydrateDict(rawVariables);
            let currentGlobalVariables = hydrateDict(rawGlobalVariables);
            const extSettings = \(persistedExtSettingsPayload);
            window.extension_settings = extSettings;
            const pendingHostCalls = {};
            let nextHostCallId = 1;
            window.__stResolveHostCall = function(callId, resultValue, errorMsg) {
              const entry = pendingHostCalls[callId];
              if (!entry) return;
              delete pendingHostCalls[callId];
              entry.detach?.();
              if (errorMsg==='AbortError') entry.reject(new DOMException('Aborted','AbortError'));
              else if (errorMsg) entry.reject(new Error(errorMsg));
              else entry.resolve(resultValue);
            };
            const eventListeners = Object.create(null);
            const stEventTypes = {
              APP_INITIALIZED: 'app_initialized',
              APP_READY: 'app_ready',
              MESSAGE_SENT: 'message_sent',
              MESSAGE_RECEIVED: 'message_received',
              MESSAGE_EDITED: 'message_edited',
              MESSAGE_DELETED: 'message_deleted',
              MESSAGE_SWIPED: 'message_swiped',
              MESSAGE_UPDATED: 'message_updated',
              USER_MESSAGE_RENDERED: 'user_message_rendered',
              CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
              STREAM_TOKEN_RECEIVED: 'stream_token_received',
              GENERATION_STARTED: 'generation_started',
              GENERATION_AFTER_COMMANDS: 'generation_after_commands',
              GENERATION_ENDED: 'generation_ended',
              GENERATION_STOPPED: 'generation_stopped',
              CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
              CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
              CHAT_CHANGED: 'chat_changed',
              OAI_PRESET_CHANGED_AFTER: 'oai_preset_changed_after',
              PRESET_CHANGED: 'preset_changed',
              SETTINGS_UPDATED: 'settings_updated',
              WORLDINFO_UPDATED: 'worldinfo_updated',
              WORLDINFO_SETTINGS_UPDATED: 'worldinfo_settings_updated',
              WORLD_INFO_ACTIVATED: 'world_info_activated',
              CHARACTER_EDITED: 'character_edited'
            };
            function syncPresetEntriesToHost() {
              flushPendingStorage();
              const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
              if (oai) window.__yjSyncActivePreset(oai,postBridge);
            }
            function saveSettingsToHost() {
              syncPresetEntriesToHost();
              return runtime.savePreferences();
            }
            window.syncPresetEntriesToHost = syncPresetEntriesToHost;
            // Keep the same listener table for streaming and page imports.
            // __yjInstall attaches the shared emitter before any plugin runs.
            const stEventSource = {events:eventListeners, __yjBusMode:'resident'};
            window.__stEventSource = stEventSource;
            window.__yjReceiveHostEvent = (name,args) =>
              name===stEventTypes.APP_INITIALIZED || name===stEventTypes.APP_READY
                ? undefined : stEventSource.deliver(name,args);
            function refreshModelSettings(nextOAI) {
              // Static imports retain the original reference across page events.
              if (nextOAI!==initialOAISettings) {
                for (const key of Object.keys(initialOAISettings)) delete initialOAISettings[key];
                Object.assign(initialOAISettings,nextOAI);
              }
              window.oai_settings = initialOAISettings;
              const module=window.__stOpenAIModule;
              if (module) {
                module.oai_settings=initialOAISettings;
                module.refreshActivePreset?.();
              }
            }
            window.__stApplyActivePresetPayload = function(nextName, nextOAI) {
              if (typeof nextName === 'string') presetName = nextName;
              if (nextOAI && typeof nextOAI === 'object') {
                refreshModelSettings(nextOAI);
              }
              stEventSource.emit(stEventTypes.PRESET_CHANGED, presetName);
              stEventSource.emit(stEventTypes.OAI_PRESET_CHANGED_AFTER, presetName);
            };
            let scriptButtonsList = [];
            function syncAndRenderScriptButtons() {
              const bar = document.getElementById('xb-script-buttons-bar');
              if (bar) {
                bar.innerHTML = '';
                scriptButtonsList.forEach(function(b) {
                  if (b.visible === false) return;
                  const btn = document.createElement('button');
                  btn.id = 'xb-btn-' + b.name;
                  btn.type = 'button';
                  btn.className = 'xb-script-btn';
                  btn.textContent = b.name;
                  btn.addEventListener('click', function() {
                    stEventSource.emit('button:' + b.name);
                    stEventSource.emit('xb_script_btn_' + b.name);
                  });
                  bar.appendChild(btn);
                });
              }
              const visibleNames = scriptButtonsList.filter(function(b) { return b.visible !== false; }).map(function(b) { return b.name; });
              postBridge({ type: 'syncScriptButtons', buttons: visibleNames });
            }
            window.__stScriptModule = {
              saveSettings: saveSettingsToHost,
              saveSettingsDebounced: saveSettingsToHost,
              eventSource: stEventSource,
              event_types: stEventTypes
            };
            window.__stOpenAIModule = {
              oai_settings: initialOAISettings
            };
            window.__stWorldInfoModule = {
              world_info: {},
              selected_world_info: []
            };
            window.oai_settings = initialOAISettings;
            window.toastr = {
              info: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              success: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              warning: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              error: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); }
            };
            // Extensions can publish a different global on ready. Keep the native
            // bridge bound to this document and its original event bus.
            const hostHelper = {
              getVariables: function(opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (type === 'global') return Object.assign({}, currentGlobalVariables);
                if (type !== 'chat') return {};
                return Object.assign({}, currentVariables);
              },
              getVar: function(key, opts) {
                const target = hostHelper.getVariables(opts);
                const k = String(key || '');
                if (!k) return undefined;
                if (Object.prototype.hasOwnProperty.call(target, k)) return target[k];
                const parts = k.split('.');
                let cur = target;
                for (let i = 0; i < parts.length; i++) {
                  if (cur && typeof cur === 'object' && Object.prototype.hasOwnProperty.call(cur, parts[i])) {
                    cur = cur[parts[i]];
                  } else { return undefined; }
                }
                return cur;
              },
              setVar: function(key, val, opts) {
                const k = String(key || '').trim();
                if (!k) return;
                const patch = {};
                patch[k] = val;
                hostHelper.insertOrAssignVariables(patch, opts);
              },
              replaceVariables: function(nextVars, opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (nextVars && typeof nextVars === 'object') {
                  if (type === 'global') {
                    currentGlobalVariables = hydrateDict(nextVars);
                    postBridge({ type: 'replaceGlobalVariables', variables: serializeDict(currentGlobalVariables) });
                    return Object.assign({}, currentGlobalVariables);
                  }
                  if (type !== 'chat') return {};
                  currentVariables = hydrateDict(nextVars);
                  postBridge({ type: 'replaceVariables', variables: serializeDict(currentVariables) });
                }
                return Object.assign({}, currentVariables);
              },
              setChatMessages: function(messages) {
                const updates = [];
                if (Array.isArray(messages)) {
                  messages.forEach(function(item) {
                    if (!item || typeof item !== 'object') return;
                    const index = item.message_id;
                    if (!Number.isInteger(index)) return;
                    const id = index < 0 ? initialChat.length + index : index;
                    if (id >= 0 && id < initialChat.length && initialChat[id].sequence !== 0 && !initialChat[id].is_hearing_projection) {
                      const nextText = typeof item.message === 'string'
                        ? item.message
                        : (typeof item.mes === 'string' ? item.mes : null);
                      if (nextText !== null) {
                        initialChat[id].mes = nextText;
                        initialChat[id].message = nextText;
                        window.__yjSyncChatDOM?.(initialChat,id);
                        if (initialChat[id].turn_id) {
                          updates.push({
                            turn_id: String(initialChat[id].turn_id),
                            is_user: !!initialChat[id].is_user,
                            message: nextText
                          });
                        }
                        stEventSource.emit(stEventTypes.MESSAGE_EDITED, id);
                        stEventSource.emit(stEventTypes.MESSAGE_UPDATED, id);
                      }
                    }
                  });
                }
                if (updates.length > 0) postBridge({ type: 'setChatMessages', updates: updates });
                return initialChat;
              },
              stopGeneration: function() {
                const active=Object.keys(abortControllersByTurn);
                active.forEach(function(k) {
                  try { abortControllersByTurn[k].abort(); } catch (_) {}
                });
                return active.length>0;
              },
              injectPrompts: function(list) {
                const items = Array.isArray(list) ? list : (list && typeof list === 'object' ? [list] : []);
                postBridge({ type: 'injectPrompts', items: items });
                return true;
              },
              uninjectPrompts: function(ids) {
                const idList = Array.isArray(ids) ? ids.map(String) : (ids ? [String(ids)] : []);
                postBridge({ type: 'uninjectPrompts', ids: idList });
                return true;
              },
              generateRaw: function(opts) {
                const callId = hostPageID + ':' + (nextHostCallId++);
                let promptText = '';
                let systemPrompt = null;
                let structuredMessages = null;
                let customAPI = null;
                if (typeof opts === 'string') {
                  promptText = opts;
                } else if (opts && typeof opts === 'object') {
                  if (typeof opts.prompt === 'string') promptText = opts.prompt;
                  else if (typeof opts.user_input === 'string') promptText = opts.user_input;
                  if (Array.isArray(opts.ordered_prompts)) {
                    const mapped = [];
                    opts.ordered_prompts.forEach(function(p) {
                      if (typeof p === 'string' && p) mapped.push({ role: 'user', content: p });
                      else if (p && typeof p === 'object' && typeof p.content === 'string' && p.content) {
                        mapped.push({ role: p.role || 'user', content: p.content });
                      }
                    });
                    if (mapped.length > 0) structuredMessages = mapped;
                    promptText = mapped.map(function(m) { return m.content; }).join('\\n\\n');
                  }
                  if (Array.isArray(opts.injects) && opts.injects.length > 0) {
                    const base = structuredMessages || (promptText ? [{ role: 'user', content: promptText }] : []);
                    opts.injects.forEach(function(inj) {
                      if (inj && typeof inj.content === 'string' && inj.content) {
                        base.push({ role: inj.role || 'system', content: inj.content });
                      }
                    });
                    structuredMessages = base;
                  }
                  if (typeof opts.system_prompt === 'string') systemPrompt = opts.system_prompt;
                  else if (typeof opts.systemPrompt === 'string') systemPrompt = opts.systemPrompt;
                  if (opts.custom_api && typeof opts.custom_api === 'object') {
                    customAPI = opts.custom_api;
                    for (const key of ['apiurl','url','custom_url','reverse_proxy']) {
                      const value = customAPI[key];
                      if (typeof value === 'string' && /^yuejing-st:\\/\\/localhost\\/proxy\\//i.test(value)) {
                        customAPI = {...customAPI,[key]:residentRequestAddress(value)};
                      }
                    }
                  }
                }
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({
                    type: 'generateRaw',
                    callId: callId,
                    prompt: promptText,
                    systemPrompt: systemPrompt,
                    messages: structuredMessages,
                    customAPI: customAPI
                  });
                });
              },
              generate: function(opts) {
                return hostHelper.generateRaw(typeof opts === 'string' ? { user_input: opts } : (opts || {}));
              },
              generateQuietPrompt: function(opts) {
                return hostHelper.generateRaw(typeof opts === 'string' ? { prompt: opts } : (opts || {}));
              },
              callGenericPopup: function(html, type, inputValue, opts) {
                const callId = hostPageID + ':' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({
                    type: 'callGenericPopup',
                    callId: callId,
                    html: String(html || ''),
                    popupType: type !== undefined && type !== null ? String(type) : 'text',
                    inputValue: inputValue !== undefined && inputValue !== null ? String(inputValue) : '',
                    title: (opts && opts.title) ? String(opts.title) : '扩展交互弹窗',
                    okButton: (opts && opts.okButton) ? String(opts.okButton) : '确定',
                    cancelButton: (opts && opts.cancelButton) ? String(opts.cancelButton) : '取消'
                  });
                });
              },
              substituteParams: function(text) {
                return String(text || '')
                  .replace(/\\{\\{user\\}\\}/gi, userName1)
                  .replace(/\\{\\{char\\}\\}/gi, charName2)
                  .replace(/\\{\\{(getvar|getglobalvar|xbgetvar|var)::([^{}]+)\\}\\}/gi, function(_, kind, k) {
                    const isG = kind.toLowerCase() === 'getglobalvar';
                    const v = hostHelper.getVar(k, { type: isG ? 'global' : 'chat' });
                    if (v === undefined || v === null) return '';
                    return typeof v === 'string' ? v : JSON.stringify(v);
                  });
              },
              getPresetNames: function() {
                const names = Array.isArray(initialPresetsList) ? initialPresetsList.map(function(p) { return p.name; }).filter(Boolean) : [];
                return names.length > 0 ? names : [presetName];
              },
              getLoadedPresetName: function() { return presetName; },
              getPreset: function() { return initialOAISettings; },
              setPreset: function(name, data) {
                if (name && name !== 'current' && name !== 'in_use' && name !== boundPresetName)
                  throw new Error('Only the active preset can be edited');
                if (data && typeof data === 'object') {
                  Object.assign(initialOAISettings, data);
                  syncPresetEntriesToHost();
                }
                return initialOAISettings;
              },
              loadPreset: function(name) {
                const callId = hostPageID + ':' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'loadPreset', callId: callId, name: String(name || '') });
                });
              },
              getScriptButtons: function() {
                return scriptButtonsList.map(function(b) { return { name: b.name, visible: b.visible !== false }; });
              },
              appendInexistentScriptButtons: function(names) {
                const list = Array.isArray(names) ? names : \(initialButtonsPayload);
                list.forEach(function(item) {
                  const title = (typeof item === 'string') ? item : (item && item.name ? String(item.name) : '');
                  if (!title) return;
                  if (!scriptButtonsList.some(function(b) { return b.name === title; })) {
                    scriptButtonsList.push({ name: title, visible: (item && typeof item.visible === 'boolean') ? item.visible : true });
                  }
                });
                syncAndRenderScriptButtons();
                return hostHelper.getScriptButtons();
              },
              replaceScriptButtons: function(btns) {
                const arr = Array.isArray(btns) ? btns : [];
                scriptButtonsList = arr.map(function(item) {
                  const title = (typeof item === 'string') ? item : (item && item.name ? String(item.name) : '');
                  return title ? { name: title, visible: (item && typeof item.visible === 'boolean') ? item.visible : true } : null;
                }).filter(Boolean);
                syncAndRenderScriptButtons();
                return hostHelper.getScriptButtons();
              },
              eventOn: (...args) => stEventSource.on(...args),
              eventMakeFirst: (...args) => stEventSource.makeFirst(...args),
              eventOnce: (...args) => stEventSource.once(...args),
              eventOff: (...args) => stEventSource.off(...args),
              eventEmit: (...args) => stEventSource.emit(...args)
            };
            window.TavernHelper = hostHelper;
            hostHelper.substitudeMacros = hostHelper.substituteParams;
            window.generateRaw = hostHelper.generateRaw;
            window.generateQuietPrompt = hostHelper.generateQuietPrompt;
            window.callGenericPopup = hostHelper.callGenericPopup;
            window.injectPrompts = hostHelper.injectPrompts;
            window.uninjectPrompts = hostHelper.uninjectPrompts;
            window.eventOn = hostHelper.eventOn;
            window.eventEmit = hostHelper.eventEmit;
            window.getPreset = hostHelper.getPreset;
            window.setPreset = hostHelper.setPreset;
            window.loadPreset = hostHelper.loadPreset;
            window.getScriptButtons = hostHelper.getScriptButtons;
            window.appendInexistentScriptButtons = hostHelper.appendInexistentScriptButtons;
            window.replaceScriptButtons = hostHelper.replaceScriptButtons;
            window.SillyTavern = {
              getContext: function() {
                return {
                  extensionSettings: extSettings,
                  maxContext: initialOAISettings.openai_max_context,
                  chatCompletionSettings: initialOAISettings,
                  oai_settings: initialOAISettings,
                  chat: initialChat,
                  name1: userName1,
                  name2: charName2,
                  characterId: 0,
                  characters: [{ name: charName2, avatar: 'character.png' }],
                  eventSource: stEventSource,
                  event_types: stEventTypes,
                  getPresetManager: function() {
                    const pMap = Object.create(null);
                    const pNames = hostHelper.getPresetNames();
                    pNames.forEach(function(n, idx) { pMap[n] = idx; });
                    return {
                      getSelectedPresetName: function() { return presetName; },
                      getCurrentPresetName: function() { return presetName; },
                      getPresetList: function() { return { presets: initialPresetsList || [], preset_names: pMap }; },
                      getCompletionPresetByName: function(name) {
                        return name==null || name===presetName ? initialOAISettings : undefined;
                      },
                      selectPreset: function(idxOrName) {
                        const target = typeof idxOrName === 'number' ? pNames[idxOrName] : idxOrName;
                        if (target) return hostHelper.loadPreset(target);
                        return Promise.resolve(false);
                      }
                    };
                  },
                  executeSlashCommandsWithOptions: function(script) { return hostHelper.triggerSlash(script); },
                  callGenericPopup: hostHelper.callGenericPopup,
                  setExtensionPrompt: hostHelper.setExtensionPrompt,
                  injectPrompts: hostHelper.injectPrompts,
                  uninjectPrompts: hostHelper.uninjectPrompts,
                  stopGeneration: hostHelper.stopGeneration,
                  saveSettings: saveSettingsToHost,
                  saveSettingsDebounced: saveSettingsToHost
                };
              }
            };

            \(StoryTavernBrowserRuntime.javascript)
            const nativePageCall =
              (payload,progress,signal) => new Promise((resolve,reject)=>{
                const callId = hostPageID + ':' + (nextHostCallId++);
                pendingHostCalls[callId] = {resolve,reject,progress};
                if (signal && (payload.type==='serviceFetch' || payload.type==='generateRaw' || payload.type==='agentToolRequest' || payload.type==='generatePluginTurn')) {
                  if (signal.aborted) {
                    delete pendingHostCalls[callId];
                    reject(new DOMException('Aborted','AbortError'));
                    return;
                  }
                  const cancel=()=>{
                    const entry=pendingHostCalls[callId];
                    if (!entry) return;
                    delete pendingHostCalls[callId];
                    entry.detach?.();
                    postBridge({type:'abortServiceFetch',callId});
                    reject(new DOMException('Aborted','AbortError'));
                  };
                  pendingHostCalls[callId].detach=()=>signal.removeEventListener('abort',cancel);
                  signal.addEventListener('abort',cancel,{once:true});
                  if (!pendingHostCalls[callId]) return;
                }
                postBridge({...payload,callId});
              });
            const runtime = window.__yjInstall({...\(runtimeConfig),catalog:\(catalogPayload),metadata:\(metadataPayload),
              hostPreferences:{presetName,tasksEnabled:\(tasksEnabledLiteral),profiles:\(savedProfilesPayload)},
              flushSettingsStorage:flushPendingStorage,
              acceptChatVariables:values=>{currentVariables=values;}
            }, initialTasks, \(scriptsArrayJSON), postBridge, nativePageCall, requestAgentEnvelope);
            window.__yjTaskProgress=(id,text,streaming)=>pendingHostCalls[id]?.progress?.(text,streaming);
            // Capture the registry before extensions start. A list refresh
            // never calls a command. Arguments are WebKit values, not JS source.
            (function bindReviewedCommands(list,run,drain){
              const parse=JSON.parse, encode=JSON.stringify;
              const row=item=>({
                registrationID:item.registrationID,name:item.name,aliases:item.aliases,
                source:item.source,help:item.help,arguments:item.arguments
              });
              Object.defineProperty(window,'__yjReviewedCommands',{value:async (command,rawArguments)=>{
                if(typeof list!=='function' || typeof run!=='function' || typeof drain!=='function')
                  return encode({unavailable:true});
                const rows=list().map(row);
                if(command==='')return encode({rows});
                const selected=row(parse(command));
                if(typeof selected.registrationID!=='string' || !selected.registrationID ||
                   !rows.some(r=>encode(r)===encode(selected)))return encode({changed:true});
                let result;
                try {result=await run(selected.name,rawArguments,selected.registrationID);}
                finally {await drain();flushPendingStorage();}
                const {pipe,isError,isAborted,errorMessage}=result;
                return encode({result:{pipe,isError,isAborted,errorMessage}});
              }});
            })(window.__yjPluginCommands,window.__yjRunPluginCommand,runtime.drainWrites);
            runtime.stagePending(\(initialPendingPayload)[0],true);
            window.__yjUpdateProjection=(variables,catalog,globals,metadata,pending)=>{
              currentVariables=hydrateDict(variables||{});
              if (globals) currentGlobalVariables=hydrateDict(globals);
              let conflict;
              const changed=field=>{conflict ||= field;};
              runtime.refresh(catalog,metadata,undefined,changed);
              if (Array.isArray(pending)) runtime.stagePending(pending[0],false,changed);
              return conflict;
            };
            const phaseResult=(phaseID,failedPhase)=>({
              type:'hookDone',phaseID,failedPhase,
              requestWork:typeof window.fetch==='function' && (window.fetch!==window.__stOrigFetch || runtime.hasRequestWork()),
              output:runtime.hasOutputProcessor(),tools:runtime.toolNames()
            });
            let bootPromise;
            window.__stBootPluginsOnce = async function(phaseID) {
              let failedPhase=false;
              try {
                if (!bootPromise) bootPromise = window.__yjHostDOMReady.then(()=>runtime.boot())
                  .then(()=>window.__yjFlushDocumentReady?.())
                  .then(()=>runtime.announceSettings())
                  .then(()=>stEventSource.emit(stEventTypes.APP_INITIALIZED))
                  .then(()=>stEventSource.emit(stEventTypes.APP_READY));
                await bootPromise;
                hostHelper.appendInexistentScriptButtons();
              } catch (_) {
                failedPhase=true;
                postBridge({type:'runtimeIssue', kind:'load', pluginID:'host'});
              } finally {await runtime.drainWrites();flushPendingStorage();postBridge({type:'hookDone',phaseID,boot:true,failedPhase});}
            };

            let announcedUser=null,announcedChat=null,projecting=false;
            async function announceChat(chatID) {
              announcedUser=null;
              await stEventSource.emit(stEventTypes.CHAT_CHANGED, chatID);
              await stEventSource.emit(stEventTypes.OAI_PRESET_CHANGED_AFTER, presetName);
              await stEventSource.emit(stEventTypes.SETTINGS_UPDATED);
              announcedChat=chatID;
            }
            window.__yjActivateWorldInfo=async function(rowsJSON,phaseID) {
              let failedPhase=false;
              try {
                runtime.lockPending();
                const rows=JSON.parse(rowsJSON);
                if (Array.isArray(rows) && rows.length) await stEventSource.emit(stEventTypes.WORLD_INFO_ACTIVATED,rows);
              } catch (_) {
                failedPhase=true;
                postBridge({type:'scriptError',phaseID,kind:'event',pluginID:'persistent-host'});
              } finally {await runtime.drainWrites(projecting);flushPendingStorage();postBridge(phaseResult(phaseID,failedPhase));}
            };
            window.__stDispatchHostPhase = async function(stateJSON, phaseID) {
              let replyGroupID=null,failedPhase=false;
              try {
                await bootPromise;
                const s = JSON.parse(stateJSON || '{}');
                projecting=s.phase==='pre_generation' && typeof s.pendingUserJSON==='string';
                if (s.phase==='chat_changed' && outputTurn) window.__stAbortAllVirtualFetches(outputTurn.id);
                if (s.phase==='chat_changed') runtime.resetTaskOutputs(s.chatID);
                if (typeof s.presetName === 'string') presetName = s.presetName;
                if (typeof s.name1 === 'string') userName1 = s.name1;
                if (typeof s.name2 === 'string') charName2 = s.name2;
                if (s.variables && typeof s.variables === 'object') currentVariables = hydrateDict(s.variables);
                if (s.globalVariables && typeof s.globalVariables === 'object') currentGlobalVariables = hydrateDict(s.globalVariables);
                if (typeof s.allPresetsJSON === 'string') { try { initialPresetsList = JSON.parse(s.allPresetsJSON); } catch (_) {} }
                if (typeof s.chatJSON === 'string') { try { window.__yjReplaceChat(JSON.parse(s.chatJSON)); } catch (_) {} }
                if (typeof s.oaiJSON === 'string') {
                  try {
                    refreshModelSettings(JSON.parse(s.oaiJSON));
                  } catch (_) {}
                }
                if (s.phase==='post_reply' && s.groupReply===true) replyGroupID='reply:'+phaseID;
                runtime.beginGroupGeneration(projecting?s.groupGenerationID:replyGroupID);
                runtime.refresh(s.catalogJSON ? JSON.parse(s.catalogJSON) : undefined,s.metadata,s.personaDescription);
                // An unsuccessful proposal discards its page. Initialize listeners
                // on the replacement with the committed chat before exposing the
                // pending line. Never replay the previous generation or setup.
                if (projecting && s.chatID && announcedChat!==s.chatID) await announceChat(s.chatID);
                const pending=s.pendingUserJSON ? JSON.parse(s.pendingUserJSON)[0] : null;
                runtime.stagePending(!s.sendsUserEvent && pending,true);
                if (s.phase==='post_reply' || s.phase==='chat_changed') await runtime.resumeSetup();
                if (s.phase === 'post_reply') {
                  const idx=initialChat.length-1;
                  const last=initialChat[idx];
                  const visibleTip=last && (!s.turnID || last.turn_id === s.turnID);
                  const user=last?.is_user?idx:idx-1;
                  if (s.sentUserMessage && announcedUser!==s.turnID && initialChat[user]?.is_user && initialChat[user].turn_id===s.turnID) {
                    await stEventSource.emit(stEventTypes.MESSAGE_SENT,user);
                    await stEventSource.emit(stEventTypes.USER_MESSAGE_RENDERED,user);
                  }
                  if (visibleTip && !last.is_user && !last.is_system) {
                    await stEventSource.emit(stEventTypes.MESSAGE_RECEIVED, idx);
                    await stEventSource.emit(stEventTypes.CHARACTER_MESSAGE_RENDERED, idx);
                  }
                  await stEventSource.emit(stEventTypes.GENERATION_ENDED, visibleTip ? idx : -1);
                  runtime.endGroupGeneration(replyGroupID);
                  await runtime.runDue(s.due,s.turnID);
                  announcedUser=null;
                } else if (s.phase === 'chat_changed') {
                  await announceChat(s.chatID);
                } else {
                  announcedUser=null;
                  const options=runtime.beginHostGeneration(s.generationID || phaseID);
                  await stEventSource.emit(stEventTypes.GENERATION_STARTED, s.generationType || 'normal', options, false);
                  await stEventSource.emit(stEventTypes.GENERATION_AFTER_COMMANDS, s.generationType || 'normal', options, false);
                  if (s.sendsUserEvent && pending) {
                    const index=runtime.stagePending(pending,true);
                    if (index<0) throw new Error('Missing pending input');
                    announcedUser=pending.turn_id;
                    await stEventSource.emit(stEventTypes.MESSAGE_SENT,index);
                    await stEventSource.emit(stEventTypes.USER_MESSAGE_RENDERED,index);
                  }
                  // Prompt-ready and settings-ready run against the actual wire draft below.
                }
                syncPresetEntriesToHost();
              } catch (e) {
                failedPhase=true;
                postBridge({ type: 'scriptError', phaseID, kind: 'event', pluginID: 'persistent-host' });
              } finally {
                runtime.endGroupGeneration(replyGroupID);
              }
              await runtime.drainWrites(projecting);
              flushPendingStorage();
              runtime.lockPending();
              postBridge(phaseResult(phaseID,failedPhase));
            };

            let outputTurn=null;
            window.addEventListener?.('pagehide',()=>{
              if (outputTurn) window.__stAbortAllVirtualFetches(outputTurn.id);
            },{once:true});
            function stopOutput(id,success=false) {
              if (outputTurn?.id!==id) return;
              outputTurn.reply.active=false;
              outputTurn=null;
              runtime.endHostTransfer(id,success);
            }
            function enqueueOutput(args,final) {
              const turn=outputTurn;
              if (!turn || turn.id!==args.id || turn.closing) return;
              turn.closing=final;
              const current=()=>turn===outputTurn && turn.reply.active;
              turn.tail=turn.tail.then(async()=>{
                if (!current()) return;
                if (!final) {
                  if (args.sequence<=turn.sequence) return;
                  if (!runtime.hasOutputProcessor() || args.sequence!==turn.sequence+1 || typeof args.delta!=='string')
                    throw new Error('Missing output segment');
                  turn.sequence=args.sequence;
                } else if ((args.sequence ?? 0)!==turn.sequence) {
                  throw new Error('Incomplete output stream');
                }
                const result=final?await runtime.processReply(args.text,args.calls,args.native,turn.reply,args.formatted):
                  {text:await runtime.processPartial(turn.reply,args.delta,args.redraw)};
                if (!current()) return;
                if (turn.sequence && result.text!==turn.lastPreview) {
                  turn.lastPreview=result.text;
                  if (!final) postBridge({type:'processedPartial',turnReqId:turn.id,sequence:turn.sequence,text:result.text});
                  if (eventListeners[stEventTypes.STREAM_TOKEN_RECEIVED]?.length)
                    await stEventSource.emit(stEventTypes.STREAM_TOKEN_RECEIVED,result.text);
                }
                if (final && current()) await runtime.drainWrites(projecting);
                if (final && current()) {
                  flushPendingStorage();
                  postBridge({type:'processedReply',turnReqId:turn.id,sequence:turn.sequence,text:result.text,handled:result.handled});
                  stopOutput(turn.id,true);
                }
              }).catch(()=>{
                if (!current()) return;
                stopOutput(turn.id);
                postBridge({type:'runtimeIssue',stage:'output',kind:'output',...turn.reply.outputIssue});
                postBridge({type:'virtualTurnError',turnReqId:turn.id,stage:'output'});
              });
              return turn.tail;
            }
            // Plain SSE listeners see parser text, never wire bytes. Filtered
            // output is delivered by enqueueOutput only after transformation.
            window.__yjProcessPreview=(id,text)=>{
              const turn=outputTurn;
              if(!turn || turn.id!==id || turn.closing || typeof text!=='string')return;
              turn.tail=turn.tail.then(async()=>{
                if(turn!==outputTurn || !turn.reply.active || text===turn.lastPreview)return;
                turn.lastPreview=text;
                await stEventSource.deliver(stEventTypes.STREAM_TOKEN_RECEIVED,[text]);
              });
              return turn.tail;
            };
            window.__yjProcessPartial=args=>enqueueOutput(args,false);
            window.__yjProcessReply=args=>enqueueOutput(args,true);
            window.__stExecuteTurnFetch = async function(turnReqId, pluginBodyJSON, boundNativeNames, extraPromptsJSON) {
              let turn;
              try {
                if (typeof window.fetch !== 'function' || (window.fetch === window.__stOrigFetch && !runtime.hasRequestWork())) {
                  postBridge({ type: 'virtualTurnNotHooked', turnReqId: turnReqId });
                  return;
                }
                if (outputTurn) window.__stAbortAllVirtualFetches(outputTurn.id);
                turn=outputTurn={id:turnReqId,reply:runtime.newReply(),sequence:0,lastPreview:'',
                                       closing:false,tail:Promise.resolve()};
                const ac = new AbortController();
                agentAbortController?.abort();
                abortControllersByTurn[turnReqId] = ac;
                turnBySignal.set(ac.signal, turnReqId);
                let extraPrompts=[];
                if (typeof extraPromptsJSON === 'string' && extraPromptsJSON.trim()) {
                  try {
                    const parsedExtra = JSON.parse(extraPromptsJSON);
                    if (Array.isArray(parsedExtra)) extraPrompts = parsedExtra;
                  } catch (_) {}
                }
                const prepared = await runtime.prepareRequest(JSON.parse(pluginBodyJSON),turn.reply,boundNativeNames,
                                                              projecting ? turnReqId : null, extraPrompts);
                if(!ac.signal.aborted && outputTurn===turn) {
                  runtime.beginHostTransfer(turnReqId,ac,prepared.stream===true);
                  // A cancellation may land after fetch resolved, while output
                  // hooks still own the turn. Never flush that stale tail.
                  ac.signal.addEventListener('abort',()=>{
                    if(outputTurn!==turn)return;
                    turn.cancelled=true;
                    stopOutput(turnReqId);
                    postBridge({type:'virtualTurnError',turnReqId,aborted:true});
                  },{once:true});
                }
                if (ac.signal.aborted || outputTurn!==turn) throw new DOMException('Aborted','AbortError');
                await runtime.drainWrites(projecting);
                if (ac.signal.aborted) throw new DOMException('Aborted','AbortError');
                flushPendingStorage();
                let pending;
                dispatchingTurn = turnReqId;
                try {
                  pending = window.fetch('/api/backends/chat-completions/generate', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'Accept': 'text/event-stream, application/json', [turnHeader]: turnReqId },
                    body: JSON.stringify(prepared),
                    signal: ac.signal
                  });
                } finally {
                  dispatchingTurn = null;
                }
                const res = await pending;
                if (turn!==outputTurn) return;
                const status = res.status || 200;
                const ct = (res.headers && res.headers.get ? res.headers.get('content-type') : '') || 'text/event-stream';
                let fullText = '';
                if (res.body && typeof res.body.getReader === 'function') {
                  const reader = res.body.getReader();
                  const decoder = new TextDecoder('utf-8');
                  while (true) {
                    const step = await reader.read();
                    if (turn!==outputTurn) return;
                    if (step.done) break;
                    const textChunk = decoder.decode(step.value, { stream: true });
                    if (textChunk) {
                      fullText += textChunk;
                      postBridge({ type: 'virtualTurnChunk', turnReqId: turnReqId, status: status, contentType: ct, textChunk,
                                   streamEvent: !!eventListeners[stEventTypes.STREAM_TOKEN_RECEIVED]?.length });
                    }
                  }
                  const tail = decoder.decode();
                  if (tail) {
                    fullText += tail;
                    postBridge({ type: 'virtualTurnChunk', turnReqId: turnReqId, status: status, contentType: ct, textChunk: tail,
                                 streamEvent: !!eventListeners[stEventTypes.STREAM_TOKEN_RECEIVED]?.length });
                  }
                } else {
                  fullText = await res.text();
                }
                if (turn!==outputTurn) return;
                syncPresetEntriesToHost();
                postBridge({ type: 'virtualTurnDone', turnReqId: turnReqId, status: status, contentType: ct, fullText: fullText,
                  sourceRequest:requestForResponse.get(res) || null,restored:!requestForResponse.has(res) });
              } catch (error) {
                if (turn?.cancelled || (outputTurn && outputTurn.id!==turnReqId)) return;
                stopOutput(turnReqId);
                postBridge({ type: 'virtualTurnError', turnReqId: turnReqId, aborted:error?.name==='AbortError' });
              } finally {
                delete abortControllersByTurn[turnReqId];
              }
            };

            window.__stAbortAllVirtualFetches = function(turnReqId) {
              stopOutput(turnReqId);
              const ac = abortControllersByTurn[turnReqId];
              if (ac) {
                try { ac.abort(); } catch (_) {}
                delete abortControllersByTurn[turnReqId];
              }
              // A plugin may have omitted the original AbortSignal when rebuilding the request.
              Object.keys(pendingStreams).forEach(function(reqId) {
                if (pendingStreams[reqId]?.turnReqId === turnReqId) {
                  cancelStream(reqId, pendingStreams[reqId], false);
                }
              });
            };
          })();
          </script>
        </head>
        <body>
          <div id="xb-script-buttons-bar"></div>
          <div id="top-settings-holder"></div>
          <div id="rm_extensions_block"></div>
          <div id="qr--bar"><div class="qr--buttons"></div></div>
          <div id="yj-current-settings" hidden></div>
          <div id="user_avatar_block" hidden><div class="avatar-con selected"><div class="avatar"><img alt=""></div></div></div>
          <div id="yj-message-tools" hidden>
            <button id="yj-previous-message" type="button">上一条</button>
            <span id="yj-message-label" aria-live="polite"></span>
            <button id="yj-next-message" type="button">下一条</button>
          </div>
          <div id="chat"></div>
          <div id="form_sheld">
            <div id="leftSendForm"></div>
            <form id="send_form"><textarea id="send_textarea" hidden></textarea><button type="button" id="send_but" hidden></button></form>
            <div id="rightSendForm"></div>
          </div>
          <button id="options_button" type="button" hidden aria-hidden="true"></button>
          <div id="options" hidden></div>
          <div id="movingDivs"></div>
          <button id="update_oai_preset" type="button" hidden></button>
          <button id="extensionsMenuButton" type="button" hidden aria-hidden="true"></button>
          <div id="extensionsMenu"></div>
          <div id="extensions_settings"></div>
          <div id="extensions_settings2"></div>
          \(hiddenModelControls)
        </body>
        </html>
        """
    }
}

// MARK: - Character changes reviewed against the current interactive panel

extension StoryPersistentWebHost {
    private var characterReviewEpochScript: String {
        "window.__yjRuntime?.receiveCharacterEpoch?.('\(personaEpoch.uuidString)');"
    }

    private func requestPluginWorkshop(_ message: [String: Any]) {
        guard let id = message["callId"] as? String, id.hasPrefix(pageID + ":") else { return }
        do {
            guard let owner = interactiveFiles, let suggestion = message["url"] as? String,
                  let session = message["session"] as? String, UUID(uuidString: session) == sessionID,
                  let speaker = projectedSpeaker else { throw StoryPluginCommandIssue.unavailable }
            let document = pageID
            try owner.presentWorkshop(suggestion: suggestion, authorize: { [weak self, weak owner] in
                guard let self, let owner, self.interactiveFiles === owner, self.projectedSpeaker == speaker,
                      self.canAccessTranscript, !self.hostBusy, !self.transcript.busy,
                      self.speakerBookCallID == nil, self.personaCall == nil, self.personaReceiptPage == nil,
                      StoryHostPopupCenter.shared.activePopup == nil else { throw StoryPluginCommandIssue.busy }
                try self.checkCommandPage(document, interactive: true)
            }, completion: { [weak self] installed in
                Task { @MainActor [weak self] in
                    await self?.resolveHostCallRaw(callId: id, rawJSON: installed ? "true" : "false", error: nil)
                }
            })
        } catch {
            Task { @MainActor [weak self] in
                await self?.resolveHostCallRaw(callId: id, rawJSON: "null", error: "请在当前故事的扩展面板里打开插件安装页。")
            }
        }
    }

    private func requestProjectedCharacterChange(_ message: [String: Any]) {
        guard let id = message["callId"] as? String, id.hasPrefix(pageID + ":") else { return }
        guard personaCall == nil, personaReceiptPage == nil, canAccessTranscript, !hostBusy, !transcript.busy,
              message["epoch"] as? String == personaEpoch.uuidString,
              let owner = interactiveFiles, let session = projectedSpeaker, let service = activeService,
              let change = StoryTavernCharacterReview(message, session: session) else {
            startPageOperation { host in
                await host.resolveHostCallRaw(callId: id, rawJSON: "null", error: "请在当前分支空闲的扩展面板中操作在场角色。")
            }
            return
        }
        let document = pageID, epoch = personaEpoch
        let presetID = hasRealPreset ? activePreset?.summary.id : nil
        // A persona switch and a cast change share the same cancellation
        // boundary. Closing the panel also cancels any outstanding review.
        let job = Task { @MainActor [weak self, weak owner] in
            guard let self, let owner else { return }
            @MainActor func current() throws {
                try Task.checkCancellation()
                try self.checkCommandPage(document, interactive: true)
                guard self.personaCall?.id == id, self.personaEpoch == epoch, self.personaReceiptPage == nil,
                      self.interactiveFiles === owner, self.projectedSpeaker == session, self.canAccessTranscript,
                      !self.hostBusy, !self.transcript.busy, self.speakerBookCallID == nil,
                      self.pendingNativeRequests.isEmpty, self.externalFetchTasks.isEmpty,
                      StoryHostPopupCenter.shared.activePopup == nil else { throw CancellationError() }
            }
            @MainActor func validate() async throws {
                let settled: Bool? = await self.pageWrites.readSettled {
                    do {
                        try current()
                        _ = try await self.commandProjection(session, presetID: presetID, document: document, interactive: true)
                        try current()
                        return true
                    } catch { return nil }
                }
                guard settled == true else { throw CancellationError() }
                try current()
            }
            @MainActor func candidate() async throws -> (StoryTurn, StoryReplyCandidate)? {
                switch change.target {
                case .cast:
                    return nil
                case let .title(previous, _):
                    let state = StoryTavernScriptState.load(session.id)
                    let name = state[StoryTavernCharacterReview.titleKey]?["name"] as? String ?? session.id.uuidString
                    guard previous == name else { throw CancellationError() }
                    return nil
                case let .reply(revision, tip, _, _):
                    guard self.metadataPage.transcriptBaseline(sessionID: session.id, revision: revision)?.tipID == tip,
                          let currentTurn = self.snapshotTurnsByID[tip], currentTurn.sequence > 0,
                          !currentTurn.isSystem, !currentTurn.isHearingProjection, currentTurn.assistantText != nil
                    else { throw CancellationError() }
                    let options = try await service.store.storyReplyCandidates(sessionID: session.id, expected: currentTurn)
                    guard let proposed = change.proposedReply(from: options) else { throw CancellationError() }
                    return (currentTurn, proposed)
                }
            }
            do {
                try await validate()
                let first = try await candidate()
                try current()
                try await change.confirm(sessionID: session.id, candidate: first?.1)
                try await validate()
                let latest = try await candidate()
                guard first?.0 == latest?.0, first?.1 == latest?.1 else { throw CancellationError() }
                try current()
                var receipt: [String: Any] = [
                    "saved": true, "operation": change.operation, "session": session.id.uuidString
                ]
                if case let .title(_, name) = change.target {
                    try StoryTavernScriptState.save(["name": name], key: StoryTavernCharacterReview.titleKey,
                                                    sessionID: session.id)
                    // This document stays open. Accept only its own committed
                    // file revision before the receipt can start another edit.
                    loadedScriptRevision = scriptRevision
                    receipt["name"] = name
                    personaCall = nil
                    await resolveHostCallRaw(callId: id, rawJSON: StoryTavernBrowserRuntime.payload(receipt), error: nil)
                    return
                }
                // Native calls from the previous document stop before the
                // branch transaction. updateStoryCast also compares the live profile.
                personaReceiptPage = document
                let saved: StorySession?
                if let (tip, proposal) = latest {
                    let result = try await service.selectStoryReply(proposal.id, sessionID: session.id, expected: tip)
                    guard result.id != tip.id else { throw CancellationError() }
                    saved = nil
                } else {
                    saved = try await service.updateStoryCast(change.cast, expected: session)
                }
                if !Task.isCancelled, pageID == document, personaEpoch == epoch, interactiveFiles === owner,
                   personaCall?.id == id, canAccessTranscript {
                    await resolveHostCallRaw(callId: id, rawJSON: StoryTavernBrowserRuntime.payload(receipt), error: nil)
                }
                let samePage = !tornDown && pageID == document
                let container = samePage ? webView.superview : nil
                if samePage {
                    personaCall = nil
                    retireProjection()
                }
                // A close immediately after commit must not lose the change.
                StoryHostLiveBridgeState.shared.retireManualPages(sessionID: session.id)
                if let saved {
                    NotificationCenter.default.post(name: StoryHostPersonaReview.didChange, object: saved)
                } else {
                    StoryPluginTranscriptHost.changes.send(.init(
                        sessionID: session.id, previousTip: latest?.0.id, turns: nil
                    ))
                }
                guard !Task.isCancelled, interactiveFiles === owner, isInteractivePresented,
                      let container, container.window?.windowScene?.activationState == .foregroundActive else { return }
                interactiveNoticeHandler?("本分支已更新，正在重载面板。原面板的身份分享已结束。")
                _ = await ensureBootstrappedForInteractiveSheet(service: service, owner: container)
            } catch {
                guard pageID == document else { return }
                if personaReceiptPage == document {
                    personaReceiptPage = nil
                    if personaEpoch != epoch {
                        runScriptIgnoringResult("window.__yjRuntime?.receiveSharedPersonas?.(null);")
                        rejectPersonaChange(id)
                    }
                }
                guard personaCall?.id == id, personaEpoch == epoch else { return }
                personaCall = nil
                await resolveHostCallRaw(callId: id, rawJSON: "null", error: "角色变更已取消，或本局内容已变化。请重新打开面板核对。")
            }
        }
        personaCall = (id, job)
    }
}

// MARK: - Voluntary persona sharing, scoped to one active panel

extension StoryPersistentWebHost {
    fileprivate func personaOffer(owner: StoryPluginFileExport) -> StoryHostPersonaOffer? {
        guard interactiveFiles === owner, canAccessTranscript, !hostBusy, !transcript.busy,
              StoryPluginTurnCenter.shared.requests[sessionID] == nil,
              personaCall == nil, personaReceiptPage == nil, StoryHostPopupCenter.shared.activePopup == nil,
              let session = projectedSpeaker, let cast = session.profile?.cast, cast.isValid else { return nil }
        return StoryHostPersonaOffer(id: personaEpoch, document: pageID, session: session,
                                     selected: personaGrant?.selected ?? [])
    }

    fileprivate func revokeSharedPersonas(invalidating: Bool = false) {
        personaEpoch = UUID()
        let pending = personaCall
        personaCall = nil
        pending?.job.cancel()
        let shared = personaGrant != nil
        personaGrant = nil
        guard !invalidating, !tornDown, personaReceiptPage == nil else { return }
        if isPageLoaded || shared {
            runScriptIgnoringResult(characterReviewEpochScript +
                (shared ? "window.__yjRuntime?.receiveSharedPersonas?.(null);" : ""))
        }
        if let pending { rejectPersonaChange(pending.id) }
    }

    private func validatePersonaPage(_ grant: StoryPluginPersonaGrant, document: String, epoch: UUID,
                                     owner: StoryPluginFileExport) async throws -> LibraryService {
        guard let service = activeService else { throw StoryPluginPersonaGrant.Failure.unavailable }
        let session = grant.expected
        let presetID = hasRealPreset ? activePreset?.summary.id : nil
        @MainActor func current() throws {
            try checkCommandPage(document, interactive: true)
            guard personaEpoch == epoch, personaReceiptPage == nil, interactiveFiles === owner, !hostBusy,
                  !transcript.busy, canAccessTranscript, speakerBookCallID == nil,
                  StoryPluginTurnCenter.shared.requests[sessionID] == nil,
                  pendingNativeRequests.isEmpty, externalFetchTasks.isEmpty,
                  StoryHostPopupCenter.shared.activePopup == nil, session == projectedSpeaker,
                  session.id == sessionID, StoryPresetSelection.active(sessionPresetID: session.presetID) == presetID
            else { throw StoryPluginPersonaGrant.Failure.changed }
        }
        try current()
        var preset: StoryPresetVersion?
        if let presetID { preset = try await service.store.storyPreset(id: presetID) }
        let verified: Bool? = await pageWrites.readSettled {
            do {
                try current()
                try await grant.validate(in: service)
                return true
            } catch { return nil }
        }
        guard verified == true else { throw StoryPluginPersonaGrant.Failure.changed }
        try current()
        let tasks = StoryCustomScheduledTaskStore.isMasterEnabled()
            ? StoryTavernHostPlan.entries(preset: preset, sessionID: sessionID).filter(\.autoRuns).map(\.task) : []
        let fingerprint = Self.makeFingerprint(session: session, preset: preset, hookTasks: tasks,
            plugins: Self.enabledPluginInputs(session: session), allowExternalNet: StoryPluginBridgeSettings.allowsExternalNetwork(),
            hearingScope: projectedHearingScope)
        guard loadedFingerprint == fingerprint else { throw StoryPluginPersonaGrant.Failure.changed }
        return service
    }

    fileprivate func sharePersonas(_ offer: StoryHostPersonaOffer, selected: Set<UUID>,
                                    owner: StoryPluginFileExport) async throws {
        guard offer.document == pageID, offer.id == personaEpoch, interactiveFiles === owner else {
            throw StoryPluginPersonaGrant.Failure.changed
        }
        if selected.isEmpty {
            revokeSharedPersonas()
            interactiveNoticeHandler?("本页已停止共享身份。")
            return
        }
        guard let grant = StoryPluginPersonaGrant(session: offer.session, selecting: selected) else {
            throw StoryPluginPersonaGrant.Failure.unavailable
        }
        _ = try await validatePersonaPage(grant, document: offer.document, epoch: offer.id, owner: owner)
        let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(try grant.projection())
        guard offer.id == personaEpoch, offer.document == pageID, personaCall == nil else {
            throw StoryPluginPersonaGrant.Failure.unavailable
        }
        personaEpoch = UUID()
        personaGrant = grant
        let receipt = try? await webView.evaluateJavaScript(
            characterReviewEpochScript + "window.__yjRuntime?.receiveSharedPersonas?.(JSON.parse(\(literal)));"
        ) as? String
        guard !Task.isCancelled, receipt == grant.id.uuidString, offer.document == pageID,
              personaGrant?.id == grant.id, interactiveFiles === owner else {
            if personaGrant?.id == grant.id { revokeSharedPersonas() }
            throw StoryPluginPersonaGrant.Failure.changed
        }
        interactiveNoticeHandler?("已向本页分享 \(selected.count) 个身份。请重新打开插件的身份列表查看。")
    }

    private func rejectPersonaChange(_ callID: String) {
        startPageOperation { host in
            await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: "身份切换已取消，或本页没有可用的授权。")
        }
    }

    private func requestPersonaChange(_ message: [String: Any]) {
        guard let callID = message["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
        guard personaCall == nil, StoryPluginTurnCenter.shared.requests[sessionID] == nil,
              let owner = interactiveFiles, let grant = personaGrant,
              let id = message["grant"] as? String, let avatar = message["avatar"] as? String,
              let change = try? grant.change(avatar: avatar, grant: id) else {
            rejectPersonaChange(callID)
            return
        }
        let document = pageID, epoch = personaEpoch
        let job = Task { @MainActor [weak self, weak owner] in
            guard let self, let owner else { return }
            do {
                _ = try await validatePersonaPage(grant, document: document, epoch: epoch, owner: owner)
                try await StoryHostPersonaReview.confirm(change, sessionID: sessionID)
                let service = try await validatePersonaPage(grant, document: document, epoch: epoch, owner: owner)
                // Stop new native work before yielding to the store. A page
                // replacement invalidates this seal along with its call ID.
                personaReceiptPage = document
                let saved = try await service.updateStoryCast(change.cast, expected: grant.expected)
                // Return only the already shared alias. No callbacks from this
                // page may read the new persona's books.
                if !Task.isCancelled, pageID == document, interactiveFiles === owner,
                   personaEpoch == epoch, canAccessTranscript {
                    let receipt = StoryTavernBrowserRuntime.payload(["grant": id, "avatar": avatar])
                    await resolveHostCallRaw(callId: callID, rawJSON: receipt, error: nil)
                }
                let sameDocument = !tornDown && pageID == document
                let container = sameDocument ? webView.superview : nil
                if sameDocument {
                    personaCall = nil
                    retireProjection()
                }
                // The store can finish just before the panel closes. Publish
                // the actual saved session even if the original page is gone.
                StoryHostLiveBridgeState.shared.retireManualPages(sessionID: saved.id)
                NotificationCenter.default.post(name: StoryHostPersonaReview.didChange, object: saved)
                guard !Task.isCancelled, interactiveFiles === owner, isInteractivePresented,
                      let container, container.window?.windowScene?.activationState == .foregroundActive else { return }
                interactiveNoticeHandler?("本局身份已切换，正在重载扩展页。本次分享已结束。")
                _ = await ensureBootstrappedForInteractiveSheet(service: service, owner: container)
            } catch {
                if pageID == document, personaReceiptPage == document {
                    personaReceiptPage = nil
                    if personaEpoch != epoch {
                        runScriptIgnoringResult("window.__yjRuntime?.receiveSharedPersonas?.(null);")
                        rejectPersonaChange(callID)
                    }
                }
                guard personaEpoch == epoch, pageID == document, personaCall?.id == callID else { return }
                personaCall = nil
                rejectPersonaChange(callID)
            }
        }
        personaCall = (callID, job)
    }
}

// MARK: - Current, visible extension panel only

extension StoryPersistentWebHost {
    fileprivate func cancelSpeakerBook() {
        worldbookApprovals.discard()
        guard let id = speakerBookCallID else { return }
        speakerBookCallID = nil
        if let operation = serviceOperations[id] { pageOperations[operation]?.cancel() }
        startPageOperation { host in
            await host.resolveHostCallRaw(callId: id, rawJSON: "null", error: "已取消本次内容操作。")
        }
    }

    private func handleSpeakerBook(_ request: [String: Any]) {
        guard let id = request["callId"] as? String, id.hasPrefix(pageID + ":"), serviceOperations[id] == nil else { return }
        guard canAccessTranscript, !hostBusy, !transcript.busy, speakerBookCallID == nil,
              personaCall == nil, personaReceiptPage == nil, pendingNativeRequests.isEmpty,
              let speaker = projectedSpeaker, let service = activeService, let owner = interactiveFiles,
              StoryHostPopupCenter.shared.activePopup == nil else {
            startPageOperation { host in
                await host.resolveHostCallRaw(callId: id, rawJSON: "null", error: "请在本局扩展面板空闲时操作。")
            }
            return
        }
        speakerBookCallID = id
        let document = pageID
        let state = loadedScriptRevision
        let legacy = StoryWorldBookGroupSettings.loadMap()
        let deleting = request["type"] as? String == "deleteWorldInfo"
        let importing = request["type"] as? String == "importFromExternalUrl"
        let storingDocument = request["type"] as? String == "saveDataBankText"
        let presetID = hasRealPreset ? activePreset?.summary.id : nil
        startPageOperation(nativeRequest: true, serviceCall: id) { host in
            @MainActor func current() -> Bool {
                !Task.isCancelled && host.speakerBookCallID == id && host.canAccessTranscript &&
                    host.personaCall == nil && host.personaReceiptPage == nil && !host.transcript.busy &&
                    host.interactiveFiles === owner && host.pageID == document && host.projectedSpeaker == speaker &&
                    state == host.loadedScriptRevision && state == host.scriptRevision &&
                    legacy == StoryWorldBookGroupSettings.loadMap()
            }
            @MainActor func check() async throws {
                guard current() else { throw CancellationError() }
                _ = try await host.commandProjection(speaker, presetID: presetID, document: document, interactive: true)
                guard current() else { throw CancellationError() }
            }
            let json: String
            let failure: String?
            do {
                guard !host.hostBusy else { throw CancellationError() }
                host.hostBusy = true
                defer { host.releaseHost() }
                await host.pendingSave?.value
                try await check()
                if storingDocument {
                    let note = try StoryPluginContentImport.Document(request, session: speaker)
                    guard current(), await host.worldbookApprovals.confirmImport(note.notice, session: speaker) else {
                        throw CancellationError()
                    }
                    try await check()
                    _ = try await note.save(in: service.store)
                    guard host.pageID == document, host.speakerBookCallID == id else { return }
                    json = StoryTavernBrowserRuntime.payload(["imported": "dataBank", "session": speaker.id.uuidString])
                } else if importing {
                    let source = try StoryPluginContentImport(request, sessionID: speaker.id)
                    @MainActor func permitted() -> Bool {
                        current() && host.externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
                    }
                    guard permitted() else { throw StoryPluginContentImport.Failure.offline }
                    guard await host.worldbookApprovals.confirmImport(source.downloadNotice, session: speaker) else {
                        throw CancellationError()
                    }
                    try await check()
                    let preview = try await source.load { permitted() }
                    try await check()
                    guard permitted(), await host.worldbookApprovals.confirmImport(preview.notice, session: speaker) else {
                        throw CancellationError()
                    }
                    try await check()
                    guard permitted() else { throw StoryPluginContentImport.Failure.offline }
                    let kind = try await preview.save(in: service.store)
                    // The originating panel may have closed while the store committed. Other pages still need invalidation.
                    StoryHostLiveBridgeState.shared.retireManualPages(sessionID: speaker.id)
                    guard host.pageID == document, host.speakerBookCallID == id else { return }
                    json = StoryTavernBrowserRuntime.payload(["imported": kind, "session": speaker.id.uuidString])
                } else if deleting {
                    let review = try await StoryTavernBrowserRuntime.deletionReview(request, service: service, session: speaker)
                    guard current(), await host.worldbookApprovals.confirmDeletion(review, sessionID: host.sessionID) else {
                        throw CancellationError()
                    }
                    try await check()
                    try await service.commitPluginWorldbookDeletion(review)
                    StoryHostLiveBridgeState.shared.retireManualPages(sessionID: speaker.id)
                    guard host.pageID == document, host.speakerBookCallID == id else { return }
                    host.loadedScriptRevision = host.scriptRevision
                    json = StoryTavernBrowserRuntime.payload(["deleted": review.name])
                } else {
                    let review = try await StoryTavernBrowserRuntime.speakerBookReview(request, service: service, session: speaker)
                    guard current(), await host.worldbookApprovals.confirmPrimary(review, sessionID: host.sessionID) else {
                        throw CancellationError()
                    }
                    try await check()
                    try await service.commitPluginWorldbookBinding(review)
                    StoryHostLiveBridgeState.shared.retireManualPages(sessionID: speaker.id)
                    guard current() else { throw CancellationError() }
                    json = StoryTavernBrowserRuntime.payload(["name": review.name])
                }
                failure = nil
            } catch {
                if storingDocument {
                    json = "null"
                    failure = (error as? StoryDataBankError)?.errorDescription ??
                        (error is CancellationError ? "已取消添加资料。" : "资料未保存。请检查当前分支后重试。")
                } else if importing {
                    json = "null"
                    failure = (error as? StoryPluginContentImport.Failure)?.message ??
                        (error is CancellationError ? "已取消本次文件导入。" : "导入未完成。请检查当前分支和文件。")
                } else if deleting {
                    json = "false"
                    failure = error is CancellationError ? nil : "无法删除世界书。请核对本局归属与条目版本。"
                } else {
                    json = "null"
                    failure = error is CancellationError ? "已取消本局主书操作。" : "主书绑定失败。请核对书的归属、讲者和条目版本。"
                }
            }
            guard host.speakerBookCallID == id else { return }
            host.speakerBookCallID = nil
            await host.resolveHostCallRaw(callId: id, rawJSON: json, error: failure)
        }
    }

    fileprivate func cancelTranscript() {
        guard let callID = transcript.cancel() else { return }
        rejectTranscript(callID, .cancelled)
    }

    private func rejectTranscript(_ callID: String, _ failure: StoryPluginTranscriptHost.Failure) {
        startPageOperation { host in
            await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: failure.message)
        }
    }

    private func handlePluginTurn(_ message: [String: Any]) {
        guard let callID = message["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
        guard let input = StoryPluginTurnRequest.Input(message, sessionID: sessionID, pageID: pageID),
              !hostBusy, !transcript.busy, canAccessTranscript, pendingNativeRequests.isEmpty,
              personaCall == nil, personaReceiptPage == nil, speakerBookCallID == nil,
              let speaker = projectedSpeaker, let owner = interactiveFiles, let service = activeService,
              let metadata = metadataPage.transcriptBaseline(sessionID: sessionID, revision: input.revision),
              input.tipID == metadata.tipID, StoryHostPopupCenter.shared.activePopup == nil else {
            rejectTranscript(callID, .unavailable)
            return
        }
        let document = pageID
        let scope = projectedHearingScope
        let preset = hasRealPreset ? activePreset?.summary.id : nil
        startPageOperation(nativeRequest: true, serviceCall: callID) { [weak owner] host in
            guard let owner else { return }
            @MainActor func current() -> Bool {
                !Task.isCancelled && !host.tornDown && host.canAccessTranscript && !host.transcript.busy &&
                host.pageID == document && host.interactiveFiles === owner && host.projectedSpeaker == speaker &&
                host.projectedHearingScope == scope && host.personaCall == nil && host.speakerBookCallID == nil &&
                host.metadataPage.transcriptBaseline(sessionID: host.sessionID, revision: input.revision) == metadata
            }
            do {
                let snapshot: StoryPluginTranscriptReceipt? = await host.pageWrites.readSettled {
                    guard current(), !host.hostBusy,
                          (try? await host.commandProjection(speaker, presetID: preset, document: document,
                                                            interactive: true)) != nil, current() else { return nil }
                    return try? await service.readPluginTranscript(session: speaker, expected: metadata,
                        editable: host.snapshotTurnsByID, hearingScope: scope)
                }
                guard current(), let snapshot, snapshot.editable == host.snapshotTurnsByID,
                      StoryHostPopupCenter.shared.activePopup == nil else { throw StoryTurnError.staleCount }
                let request = StoryPluginTurnRequest(input: input, session: speaker, expected: snapshot.turns) {
                    [weak host, weak owner] result, error in
                    // Regeneration may have retired the caller to isolate a
                    // rewind. Never deliver a result to the replacement page.
                    Task { @MainActor in
                        guard let host, host.pageID == document else { return }
                        guard let owner, host.interactiveFiles === owner, host.projectedSpeaker == speaker,
                              host.projectedHearingScope == scope, host.loadedScriptRevision == host.scriptRevision else {
                            await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: "当前面板已变化，请回到剧场核对发言。")
                            return
                        }
                        let json = result.map { StoryTavernBrowserRuntime.payload(["text": $0]) } ?? "null"
                        await host.resolveHostCallRaw(callId: callID, rawJSON: json, error: error)
                    }
                }
                StoryPluginTurnCenter.shared.offer(request)
            } catch {
                await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: "对话已变化或当前面板无法请求发言。")
            }
        }
    }

    private var canAccessTranscript: Bool {
        StoryPluginTurnCenter.shared.requests[sessionID] == nil && acceptsAgentRequest && agentCallID == nil && helperEnvironment?.running != true &&
            webView.isUserInteractionEnabled && !webView.isHidden && webView.superview?.isHidden == false &&
            webView.window?.windowScene?.activationState == .foregroundActive
    }

    private func handleTranscript(_ message: [String: Any], saving: Bool) {
        guard let callID = message["callId"] as? String, callID.hasPrefix(pageID + ":") else { return }
        guard let request = StoryPluginTranscriptHost.Request(
            message, callID: callID, sessionID: sessionID, saving: saving
        ), !hostBusy, !transcript.busy, canAccessTranscript,
           personaCall == nil, personaReceiptPage == nil, speakerBookCallID == nil,
           let speaker = projectedSpeaker, let owner = interactiveFiles,
           StoryHostPopupCenter.shared.activePopup == nil else {
            rejectTranscript(callID, .unavailable)
            return
        }
        let document = pageID
        let revision = loadedScriptRevision
        let scope = projectedHearingScope
        transcript.begin(request) { [weak self, weak owner] ticket in
            guard let self, let owner else { throw StoryPluginTranscriptHost.Failure.unavailable }
            return try await self.processTranscript(request, ticket: ticket, document: document, owner: owner,
                                                    speaker: speaker, revision: revision, scope: scope)
        } reply: { [weak self] json, error in
            guard let self, self.pageID == document else { return }
            await self.resolveHostCallRaw(callId: callID, rawJSON: json, error: error)
        }
    }

    private func processTranscript(
        _ request: StoryPluginTranscriptHost.Request, ticket: UUID, document: String, owner: StoryPluginFileExport,
        speaker: StorySession, revision: Data?, scope: String?
    ) async throws -> String {
        typealias Failure = StoryPluginTranscriptHost.Failure
        guard !hostBusy, let service = activeService else { throw Failure.unavailable }
        hostBusy = true
        defer { releaseHost() }
        let presetID = hasRealPreset ? activePreset?.summary.id : nil
        @MainActor func current() throws -> StoryTavernChatMetadata {
            guard transcript.isCurrent(ticket), canAccessTranscript, interactiveFiles === owner,
                  projectedSpeaker == speaker, projectedHearingScope == scope, loadedScriptRevision == revision,
                  let expected = metadataPage.transcriptBaseline(sessionID: sessionID, revision: request.revision)
            else { throw Failure.changed }
            try checkCommandPage(document, interactive: true)
            return expected
        }
        // Only reads may be repeated while older WebKit writes settle. Never
        // enqueue the review or its database commit into the queue it awaits.
        @MainActor func validated() async throws -> StoryTavernChatMetadata {
            let baseline: StoryTavernChatMetadata? = await pageWrites.readSettled {
                do {
                    _ = try current()
                    _ = try await self.commandProjection(
                        speaker, presetID: presetID, document: document, interactive: true
                    )
                    return try current()
                } catch { return nil }
            }
            guard let baseline else { throw Failure.changed }
            return baseline
        }
        let expected = try await validated()
        let editable = snapshotTurnsByID
        let receipt: StoryPluginTranscriptReceipt
        let saving = request.body != nil
        var includesVariables = false
        if let body = request.body {
            reviewingChatWrite = true
            defer { reviewingChatWrite = false }
            let baseline = activeVariables
            let review = try await service.reviewPluginTranscript(
                body: body, session: speaker, expected: expected, editable: editable, hearingScope: scope,
                expectedVariables: baseline
            )
            includesVariables = review.changesVariables
            guard try current() == expected, snapshotTurnsByID == editable, activeVariables == baseline else { throw Failure.changed }
            try await transcript.confirm(review, for: speaker, ticket: ticket)
            guard try await validated() == expected, snapshotTurnsByID == editable, activeVariables == baseline else {
                throw Failure.changed
            }
            receipt = try await service.commitPluginTranscript(review)
        } else {
            receipt = try await service.readPluginTranscript(
                session: speaker, expected: expected, editable: editable, hearingScope: scope
            )
        }
        let matching = (try? current()) == expected && snapshotTurnsByID == editable &&
            receipt.metadata.sessionID == sessionID &&
            StoryTavernChatProjection.scopeKey(session: speaker, turns: receipt.turns) == scope
        if saving {
            // The store may finish immediately before dismissal. In that case
            // ask the theater to refresh without publishing another page's data.
            StoryHostLiveBridgeState.shared.retireManualPages(sessionID: sessionID)
            if matching {
                for (id, prior) in editable where prior != receipt.editable[id] { editsSinceProjection.insert(id) }
                snapshotTurnsByID = receipt.editable
                if includesVariables { activeVariables = receipt.variables }
                // Revising the text at the tip can preserve both its UUID
                // and metadata. An older request must not own that new text.
                metadataPage.replace(receipt.metadata, renewRevision: true)
                metadataPage.publish(receipt.metadata)
            }
            StoryPluginTranscriptHost.changes.send(.init(
                sessionID: sessionID, previousTip: expected.tipID, turns: matching ? receipt.turns : nil
            ))
        }
        guard matching else { throw Failure.changed }
        // JS reconciles existing object references from this response only.
        var response: [String: Any] = [
            "saved": saving, "metadata": metadataPage.projection, "chatJSON": receipt.chatJSON
        ]
        if !saving || includesVariables { response["variables"] = receipt.variables }
        if !saving { response["globalVariables"] = workingGlobals }
        return StoryTavernBrowserRuntime.payload(response)
    }
}

// MARK: - Explicit plugin command sheet

extension StoryPersistentWebHost {
    /// No bootstrap, navigation, direct network transport, or synthetic chat event.
    /// A blank selection reads the registry of this exact, already loaded document.
    func reviewedPluginCommands(
        session: StorySession, presetID: String?, selection: StoryPluginCommandSelection?
    ) async throws -> StoryPluginCommandPage {
        guard !hostBusy else { throw StoryPluginCommandIssue.busy }
        hostBusy = true
        defer { releaseHost() }
        let document = pageID
        if let selection, selection.page.document != document { throw StoryPluginCommandIssue.changed }
        try checkCommandPage(document)
        while let save = pendingSave {
            await save.value
            try checkCommandPage(document)
            if pendingSave == save { break }
        }
        let visible = try await commandProjection(session, presetID: presetID, document: document)
        if let selection {
            guard selection.page.visible == visible, selection.page.rows.contains(selection.row) else {
                throw StoryPluginCommandIssue.changed
            }
        }
        let encoded: String
        if let selection {
            encoded = String(decoding: try JSONEncoder().encode(selection.row), as: UTF8.self)
        } else { encoded = "" }
        try checkCommandPage(document)
        let raw = try await callReviewedCommand(encoded, arguments: selection?.arguments ?? "")
        try checkCommandPage(document)
        if selection != nil {
            while let save = pendingSave {
                await save.value
                try checkCommandPage(document)
                if pendingSave == save { break }
            }
        }
        let response = try JSONDecoder().decode(StoryPluginCommandReply.self, from: Data(raw.utf8))
        if response.unavailable == true { throw StoryPluginCommandIssue.unavailable }
        if response.changed == true { throw StoryPluginCommandIssue.changed }
        let latest = try await commandProjection(session, presetID: presetID, document: document)
        try checkCommandPage(document)
        if let selection {
            guard let result = response.result else { throw StoryPluginCommandIssue.failed }
            return StoryPluginCommandPage(document: document, visible: latest, rows: selection.page.rows, result: result)
        }
        guard latest == visible else { throw StoryPluginCommandIssue.changed }
        guard let rows = response.rows, Set(rows.map(\.registrationID)).count == rows.count,
              rows.allSatisfy({ !$0.registrationID.isEmpty && !$0.name.isEmpty }) else {
            throw StoryPluginCommandIssue.failed
        }
        return StoryPluginCommandPage(document: document, visible: latest, rows: rows, result: nil)
    }

    /// No bootstrap or chat read. Only the already presented, authorized and
    /// idle document may run a fixed test in a separate WebKit content world.
    func checkHelperEnvironment(_ probe: StoryHelperEnvironmentProbe) {
        guard !hostBusy, helperEnvironment?.running != true, let speaker = projectedSpeaker else {
            probe.unavailable()
            return
        }
        do { try checkCommandPage(pageID, interactive: true) }
        catch {
            probe.unavailable()
            return
        }
        let preset = hasRealPreset ? activePreset : nil
        let plugins = Self.enabledPluginInputs(session: speaker)
        let tasks = StoryCustomScheduledTaskStore.isMasterEnabled()
            ? StoryTavernHostPlan.entries(preset: preset, sessionID: sessionID).filter(\.autoRuns).map(\.task) : []
        guard StoryPresetSelection.active(sessionPresetID: speaker.presetID) == preset?.summary.id,
              !plugins.isEmpty || StoryTavernHostPlan.hasWork(preset: preset, sessionID: sessionID),
              Self.makeFingerprint(session: speaker, preset: preset, hookTasks: tasks, plugins: plugins,
                                   allowExternalNet: StoryPluginBridgeSettings.allowsExternalNetwork(),
                                   hearingScope: projectedHearingScope) == loadedFingerprint else {
            probe.unavailable()
            return
        }
        helperEnvironment = probe
        probe.begin(in: webView)
    }

    // MARK: - Native projection of the active extension form

    fileprivate func updateOriginalPanelVisibility() {
        guard isPageLoaded, isInteractivePresented, workspace == nil else { return }
        if webView.isHidden {
            // No foreground-only browser commands or invisible HTML dialogs beneath the native form.
            cancelStandaloneAgent()
            cancelTranscript()
            cancelSpeakerBook()
            revokeSharedPersonas()
            runScriptIgnoringResult("window.__yjRuntime?.setPanelPresented?.(false);")
        } else {
            presentedOriginalDocument = pageID
            runScriptIgnoringResult(characterReviewEpochScript + "window.__yjRuntime?.setPanelPresented?.(true);")
        }
    }

    fileprivate func revealPluginSettings(_ id: String?, section: StoryPluginPanelSection = .settings) {
        guard isPageLoaded, isInteractivePresented, workspace == nil, !webView.isHidden,
              let owner = interactiveFiles else { return }
        let name = id.map { StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral($0) } ?? "null"
        let document = pageID
        let script = "window.__yjRuntime?.revealSettings?.(\(name),'\(section.rawValue)')"
        webView.evaluateJavaScript(script) { [weak self, weak owner] result, _ in
            guard let self, let owner, self.interactiveFiles === owner, self.pageID == document,
                  self.isInteractivePresented, !self.webView.isHidden, self.startupErrors.isEmpty else { return }
            guard result as? Bool != true else { return }
            let notice: String = switch section {
            case .author: "暂未找到独立入口，可从面板导航查看原版工具和脚本按钮。"
            case .tools: "当前页面还没有原版工具。"
            case .buttons: "当前页面还没有可用的脚本按钮。"
            case .settings: "未找到可定位的设置区。请在原版面板查看。"
            }
            self.interactiveNoticeHandler?(notice)
        }
    }

    func observePluginSettings(_ model: StoryPluginFormModel, owner: StoryPluginFileExport) -> String? {
        guard interactiveFiles === owner else { return nil }
        settingsObserver = model
        observedDocument = pageID
        return pageID
    }

    func stopObservingPluginSettings(_ model: StoryPluginFormModel, owner: StoryPluginFileExport) {
        guard interactiveFiles === owner, settingsObserver === model else { return }
        settingsObserver = nil
        observedDocument = nil
        // Changing modes detaches the form. Reclaiming the panel ends its draft lifetime.
        if isPageLoaded { runScriptIgnoringResult("window.__yjRuntime?.pauseSettings?.();") }
    }

    private func invalidateConflictingSettings() {
        guard !settingsRejected, isInteractivePresented, workspace == nil, isPageLoaded else { return }
        settingsRejected = true
        let document = pageID
        Task { @MainActor [weak self] in
            guard let self, self.pageID == document, self.workspace == nil, self.settingsRejected else { return }
            self.retireProjection()
            self.interactiveNoticeHandler?("设置保存失败或另一局已修改，已停用旧页面。重新载入可查看已保存的值。")
        }
    }

    func pluginSettings(
        _ target: StoryPluginSettingsTarget, edit: StoryPluginControl.Edit?, owner: StoryPluginFileExport
    ) async throws -> StoryPluginForm {
        let document = pageID
        guard await acquireHost() else { throw CancellationError() }
        defer { releaseHost() }
        @MainActor func current() throws {
            try checkCommandOwner(document, interactive: true)
            guard interactiveFiles === owner, settingsObserver != nil, observedDocument == document, !settingsRejected,
                  target.installation == StoryDeclarativePluginSettings.installationIDs[target.id],
                  projectedSpeaker?.id == sessionID,
                  StoryPresetSelection.active(sessionPresetID: projectedSpeaker?.presetID)
                    == (hasRealPreset ? activePreset?.summary.id : nil) else { throw StoryPluginCommandIssue.changed }
        }
        try current()
        if edit != nil {
            // Match the selected speaker, branch, preset and installed scripts again, just as
            // for a reviewed browser command. Passive DOM notifications never reload the chat.
            guard let speaker = projectedSpeaker else { throw StoryPluginCommandIssue.unavailable }
            _ = try await commandProjection(speaker, presetID: hasRealPreset ? activePreset?.summary.id : nil,
                                            document: document, interactive: true)
        } else {
            try await verifyCommittedScript()
        }
        try current()
        let request = StoryPluginForm.Request(plugin: target.id, edit: edit)
        let payload = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let token = UUID()
        let raw: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                guard !Task.isCancelled else { reply.resume(throwing: CancellationError()); return }
                settingsCall = CommandCall(id: token, running: edit != nil, reply: reply)
                webView.__callAsyncJavaScript(
                    "return await window.__yjPluginForm(request);",
                    arguments: ["request": payload], inFrame: nil, in: .page
                ) { [weak self] value, error in
                    let result = error == nil ? value as? String : nil
                    Task { @MainActor [weak self] in
                        guard let self, let call = self.settingsCall, call.id == token else { return }
                        self.settingsCall = nil
                        if let result { call.reply.resume(returning: result) }
                        else { call.reply.resume(throwing: StoryPluginCommandIssue.failed) }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.settingsCall?.id == token else { return }
                self.cancelSettingsCall()
            }
        }
        try await verifyCommittedScript()
        try current()
        // The page is shared by all plugins. A settings/storage delta cannot
        // attest to this field, even if it arrived while its edit was pending.
        return try JSONDecoder().decode(StoryPluginForm.self, from: Data(raw.utf8))
    }

    private func cancelSettingsCall() {
        guard let call = settingsCall else { return }
        settingsCall = nil
        if call.running { retireProjection() }
        call.reply.resume(throwing: CancellationError())
    }

    private func checkCommandPage(_ document: String, interactive: Bool = false) throws {
        try checkCommandOwner(document, interactive: interactive)
        guard loadedScriptRevision == scriptRevision else { throw StoryPluginCommandIssue.changed }
    }

    // A form always belongs to a committed page. Hash its branch file off
    // the main actor, then recheck the owner immediately before using it.
    private func verifyCommittedScript() async throws {
        let revision = await Self.committedScriptRevision(sessionID)
        guard loadedScriptRevision == revision else { throw StoryPluginCommandIssue.changed }
    }

    nonisolated private static func committedScriptRevision(_ id: UUID) async -> Data? {
        StoryTavernScriptState.snapshot(sessionID: id).map { Data(SHA256.hash(data: $0)) }
    }

    private func checkCommandOwner(_ document: String, interactive: Bool) throws {
        try Task.checkCancellation()
        guard !tornDown, isPageLoaded, loadedFingerprint != nil,
              StoryPersistentWebHostPool.shared.existingHost(for: sessionID) === self else {
            throw StoryPluginCommandIssue.unavailable
        }
        guard pageID == document else { throw StoryPluginCommandIssue.changed }
        guard isInteractivePresented == interactive, commandGenerationID == nil, workspace == nil, eligibility.requestID == nil,
              activeVirtualRequestContext == nil, activeVirtualTurns.isEmpty, !collectingHookWrites,
              pendingPhaseID == nil, inFlightBootTask == nil else { throw StoryPluginCommandIssue.busy }
    }

    private func commandProjection(_ session: StorySession, presetID: String?, document: String,
                                   interactive: Bool = false) async throws -> [StoryTurn] {
        guard let service = activeService, sessionID == session.id, let loaded = projectedSpeaker else {
            throw StoryPluginCommandIssue.unavailable
        }
        let current = try await service.store.storyCastSnapshot(sessionID)
        guard [session, loaded].allSatisfy({ value in
                  value.id == current.id && value.speakerID == current.speakerID &&
                  value.speakerCard?.sourceID == current.speakerCard?.sourceID &&
                  value.profile?.cast?.activePersona?.id == current.profile?.cast?.activePersona?.id &&
                  value.isNarratorGeneration == current.isNarratorGeneration &&
                  value.characterName == current.characterName && value.playerName == current.playerName &&
                  value.personaText == current.personaText && value.displayOpening == current.displayOpening
              }), projectedCardScope == current.cardPromptScope,
              (hasRealPreset ? activePreset?.summary.id : nil) == presetID else {
            throw StoryPluginCommandIssue.changed
        }
        var preset: StoryPresetVersion?
        if let presetID { preset = try await service.store.storyPreset(id: presetID) }
        let turns = try await service.store.storyTurns(sessionID: sessionID)
        try checkCommandOwner(document, interactive: interactive)
        let settings = HostSettings()
        let snapshot = snapshotTurnsByID
        let (visible, inputs, sameTurns) = await Self.checkedPage(current, preset: preset, turns: turns,
                                                                snapshot: snapshot, settings: settings)
        try await verifyCommittedScript()
        try checkCommandOwner(document, interactive: interactive)
        if interactive, inputs.plugins.isEmpty, inputs.tasks.isEmpty, !(settings.master && preset?.hasBrowserProcessors == true) {
            throw StoryPluginCommandIssue.unavailable
        }
        guard settings == HostSettings(), StoryPresetSelection.active(sessionPresetID: current.presetID) == presetID,
              loadedFingerprint == inputs.fingerprint, projectedHearingScope == inputs.hearing,
              sameTurns, snapshot == snapshotTurnsByID else {
            throw StoryPluginCommandIssue.changed
        }
        return visible
    }

    nonisolated private static func checkedPage(_ session: StorySession, preset: StoryPresetVersion?, turns: [StoryTurn],
        snapshot: [UUID: StoryTurn], settings: HostSettings) async -> ([StoryTurn], PageInputs, Bool) {
        let visible = session.heardTurns(turns)
        let inputs = await pageInputs(session, preset: preset, turns: visible, settings: settings)
        return (visible, inputs, StoryTavernChatProjection.editableOriginals(visible, session: session) == snapshot)
    }

    private func cancelCommandCall(_ id: UUID) {
        guard let request = commandCall, request.id == id else { return }
        commandCall = nil
        // JavaScript promises cannot be forcibly cancelled in a live page.
        // Detach the mutating document and cancel its pending native requests.
        if request.running { retireProjection() }
        request.reply.resume(throwing: CancellationError())
    }

    private func callReviewedCommand(_ encoded: String, arguments: String) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
                guard !Task.isCancelled else { reply.resume(throwing: CancellationError()); return }
                commandCall = CommandCall(id: id, running: !encoded.isEmpty, reply: reply)
                webView.__callAsyncJavaScript(
                    "return await window.__yjReviewedCommands(command,rawArguments);",
                    arguments: ["command": encoded, "rawArguments": arguments], inFrame: nil, in: .page
                ) { [weak self] value, error in
                    let payload = error == nil ? value as? String : nil
                    Task { @MainActor [weak self] in
                        guard let self, let request = self.commandCall, request.id == id else { return }
                        self.commandCall = nil
                        if request.running { self.worldbookApprovals.discard() }
                        if let payload { request.reply.resume(returning: payload) }
                        else { request.reply.resume(throwing: StoryPluginCommandIssue.failed) }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelCommandCall(id) }
        }
    }
}
