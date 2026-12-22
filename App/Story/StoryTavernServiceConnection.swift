import Foundation
import ReaderDomain
import SwiftUI

/// Only the explicit origin, route declarations and permissions are persisted.
/// Query values and bodies exist for the lifetime of a single reviewed request.
@MainActor
enum StoryTavernServiceConnection {
    static let storageKey = "story.tavern.approvedPluginService"

    static var grant: StoryTavernService.Grant? {
        guard let bytes = UserDefaults.standard.data(forKey: storageKey),
              let value = try? JSONDecoder().decode(StoryTavernService.Grant.self, from: bytes), !value.isExtras else { return nil }
        return value
    }

    static func request(
        sessionID: UUID, method: String, path: String, body: String?,
        interactive: Bool, networkAllowedOnBoot: Bool, extrasID: String? = nil
    ) async -> String {
        let started = ProcessInfo.processInfo.systemUptime
        func record(_ detail: String, success: Bool) {
            let duration = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: sessionID, pluginID: extrasID == nil ? "plugin-service" : "extras-service",
                pluginName: extrasID == nil ? "自用酒馆服务" : "Extras",
                phase: .scriptButton, engine: .wkWebViewHost, status: success ? .effective : .failed,
                durationMs: duration, detailSummary: detail
            ))
        }
        do {
            let response = try await StoryTavernService.perform(
                method: method, path: path, body: body,
                permission: {
                    guard let extrasID else { return grant }
                    guard let active = StoryTavernExtrasConnection.shared.current,
                          active.id.uuidString == extrasID else { return nil }
                    return active.grant
                },
                networkAllowed: { networkAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork() },
                approve: { request in
                    await confirm(request, sessionID: sessionID, interactive: interactive)
                },
                send: { request, valid in
                    try await transmit(request, valid: valid)
                }
            )
            let verb = method.uppercased() == "GET" ? "GET" : "POST"
            record("逐次同意 · \(verb) · HTTP \(response.status)", success: response.status < 300)
            return StoryTavernBrowserRuntime.payload([
                "status": response.status, "mime": response.contentType, "data": response.bytes.base64EncodedString()
            ] as [String: Any])
        } catch {
            let failure = (error as? StoryTavernService.Failure) ?? .failed
            record(failure.summary, success: false)
            if let extrasID, failure == .failed || failure == .redirected {
                StoryTavernExtrasConnection.shared.expire(extrasID)
            }
            return StoryTavernBrowserRuntime.payload(["failure": failure.rawValue])
        }
    }

    private static func confirm(_ request: StoryTavernService.Request, sessionID: UUID, interactive: Bool) async -> Bool {
        var prompt = "\(request.method)  \(request.target.absoluteString)"
        if request.target.scheme?.lowercased() == "http" { prompt += "\n\nHTTP 连接没有加密。" }
        if !request.query.isEmpty {
            guard let data = try? JSONSerialization.data(withJSONObject: request.query, options: [
                .prettyPrinted, .sortedKeys, .withoutEscapingSlashes
            ]) else { return false }
            prompt += "\n\n查询参数解码后如下，服务器可能会记录这些值。\n" + String(decoding: data, as: UTF8.self)
        }
        if let csrf = request.csrfURL {
            prompt += "\n\n本次还会先向同一站点请求一次防伪令牌，仅供此次提交。\nGET  \(csrf.absoluteString)"
        }
        if let body = request.body {
            if request.allowsContext {
                prompt += "\n\n此路径允许提交聊天或提示词。请先核对下方全文，含原书、密钥或其他私密信息时请拒绝。"
            }
            prompt += "\n\n即将发出的完整 JSON\n" + String(decoding: body, as: UTF8.self)
        } else {
            prompt += "\n\n没有请求正文。"
        }
        if StoryTavernOpenPermissions.isEnabled() {
            return !Task.isCancelled
        }
        let requestID = UUID()
        let message = prompt
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: requestID, sessionID: sessionID, presentWhenInteractive: interactive,
                    title: request.allowsContext && request.body != nil ? "核对可能包含聊天的请求" : "确认插件连接",
                    message: message, kind: .service,
                    defaultInput: "", okTitle: "仅允许这次", cancelTitle: "拒绝"
                ) { accepted, _ in continuation.resume(returning: accepted) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(requestID) }
        }
    }

    fileprivate static func transmit(
        _ request: StoryTavernService.Request, valid: @MainActor () -> Bool
    ) async throws -> StoryTavernService.Reply {
        // Ephemeral cookies are scoped to this request and its optional same-site
        // CSRF handshake. Neither Safari nor the reader's model session is reused.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = request.csrfURL != nil
        configuration.httpCookieAcceptPolicy = request.csrfURL == nil ? .never : .always
        let session = URLSession(configuration: configuration, delegate: StoryServiceRequestPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var outgoing = URLRequest(url: request.target)
        outgoing.httpMethod = request.method
        if let body = request.body {
            outgoing.httpBody = body
            outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let url = request.csrfURL {
            guard valid() else { throw StoryTavernService.Failure.revoked }
            let (bytes, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw StoryTavernService.Failure.csrf }
            if (300...399).contains(http.statusCode) { throw StoryTavernService.Failure.redirected }
            guard (200...299).contains(http.statusCode), http.url == url,
                  let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let token = fields["token"] as? String, !token.isEmpty,
                  !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw StoryTavernService.Failure.csrf
            }
            outgoing.setValue(token, forHTTPHeaderField: "X-CSRF-Token")
        }
        guard valid() else { throw StoryTavernService.Failure.revoked }
        let (bytes, response) = try await session.data(for: outgoing)
        guard let http = response as? HTTPURLResponse, http.url == request.target else { throw StoryTavernService.Failure.failed }
        let type = http.mimeType == "application/json" ? "application/json" : "text/plain"
        return .init(status: http.statusCode, contentType: type, bytes: bytes)
    }
}

/// An address is a user preference. Module availability belongs only to
/// this foreground, explicitly initiated discovery, never a restored grant.
@MainActor
final class StoryTavernExtrasConnection: ObservableObject {
    static let shared = StoryTavernExtrasConnection()
    private static let key = "story.tavern.extrasTarget"
    @Published private(set) var target: StoryTavernService.Grant?
    @Published private(set) var connected: StoryTavernService.Extras?
    @Published private(set) var checking = false
    @Published private(set) var errorMessage: String?
    private var pending: UUID?
    private var probe: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(StoryTavernService.Grant.self, from: data), saved.isExtras {
            target = saved
        }
    }

    var current: StoryTavernService.Extras? {
        guard let connected, connected.grant == target, StoryPluginBridgeSettings.allowsExternalNetwork() else { return nil }
        return connected
    }

    private func invalidatePages() {
        StoryPersistentWebHostPool.shared.revokeLoadedScripts()
        StoryHostLiveBridgeState.shared.retireManualPages()
        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
    }

    func disconnect(forget: Bool = false) {
        pending = nil
        probe?.cancel()
        probe = nil
        checking = false
        errorMessage = nil
        if forget {
            target = nil
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
        guard connected != nil else { return }
        connected = nil
        invalidatePages()
    }

    func expire(_ id: String) {
        guard connected?.id.uuidString == id else { return }
        disconnect()
        errorMessage = "Extras 连接失效，已停用相应模块。请核对站点后重新探测。"
    }

    /// Called only by the explicit review sheet, with its immutable target.
    func connectAfterReview(_ grant: StoryTavernService.Grant) {
        guard grant.isExtras, StoryPluginBridgeSettings.allowsExternalNetwork(),
              let encoded = try? JSONEncoder().encode(grant) else { return }
        disconnect()
        target = grant
        UserDefaults.standard.set(encoded, forKey: Self.key)
        let revision = UUID()
        pending = revision
        checking = true
        probe = Task { @MainActor [weak self] in
            guard let self, self.pending == revision, !Task.isCancelled else { return }
            defer {
                if self.pending == revision {
                    self.pending = nil
                    self.checking = false
                    self.probe = nil
                }
            }
            do {
                let discovered = try await StoryTavernService.discoverExtras(
                    grant: grant, permission: { self.pending == revision ? self.target : nil },
                    networkAllowed: { StoryPluginBridgeSettings.allowsExternalNetwork() },
                    approve: { request in
                        request.method == "GET" && request.body == nil && request.csrfURL == nil &&
                        request.target == grant.modulesURL
                    },
                    send: { request, valid in
                        try await StoryTavernServiceConnection.transmit(request, valid: valid)
                    }
                )
                guard !Task.isCancelled, self.pending == revision, self.target == grant,
                      StoryPluginBridgeSettings.allowsExternalNetwork() else { return }
                self.connected = discovered
                self.invalidatePages()
            } catch {
                guard !Task.isCancelled, self.pending == revision else { return }
                self.errorMessage = (error as? StoryTavernService.Failure)?.summary ?? "Extras 探测失败。"
            }
        }
    }
}

final class StoryServiceRequestPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }
}

@MainActor
struct StoryTavernServiceCard: View {
    let appearance: LibraryAppearance
    @AppStorage("story.tavern.approvedPluginService") private var stored = Data()
    @AppStorage(StoryPluginBridgeSettings.allowExternalNetworkKey) private var allowNetwork = true
    @State private var endpoint = ""
    @State private var routes = ""
    @State private var csrf = false
    @State private var contextRoute: String?
    @State private var pending: StoryTavernService.Grant?

    private var draft: StoryTavernService.Grant? {
        .init(endpoint: endpoint, routes: routes, fetchCSRF: csrf, contextRoute: contextRoute)
    }

    private var active: StoryTavernService.Grant? {
        try? JSONDecoder().decode(StoryTavernService.Grant.self, from: stored)
    }

    private func summary(_ grant: StoryTavernService.Grant) -> String {
        var text = grant.endpoint + "\n" + grant.routes.joined(separator: "\n")
        if let route = grant.contextRoute {
            text += "\n\n仅此路径可申请提交聊天或提示词\n" + route
        } else {
            text += "\n\n不允许聊天或提示词字段。"
        }
        if grant.fetchCSRF { text += "\nPOST 前同站点 GET /csrf-token" }
        if grant.endpoint.lowercased().hasPrefix("http:") { text += "\nHTTP 连接没有加密。" }
        return text
    }

    private var contextPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            let options = draft?.routes.filter { $0.hasPrefix("POST ") } ?? []
            Picker("聊天或提示词正文", selection: $contextRoute) {
                Text("不允许").tag(Optional<String>.none)
                ForEach(options, id: \.self) { route in
                    Text(verbatim: route).tag(Optional(route))
                }
            }
            .pickerStyle(.menu)
            .disabled(options.isEmpty)
            .accessibilityIdentifier("story.tavern.service.contextRoute")
            if let contextRoute {
                Text(verbatim: "此路径可申请发送聊天或提示词\n" + contextRoute)
                    .foregroundStyle(appearance.sealAccent)
            }
            Text("如插件确需上下文，可指定一条 JSON POST。每次仍要核对全文，修改地址或路径后需重新选择。脚本可自定义字段，请拒绝包含原书、密钥等私密内容的请求。")
        }
    }

    private func review(_ grant: StoryTavernService.Grant) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("允许本机已启用的插件在各局申请这些连接？每次仍需确认完整目标和发送内容。")
                    Text(verbatim: summary(grant))
                        .font(.footnote.monospaced()).textSelection(.enabled)
                    if grant.contextRoute != nil {
                        Text("这项授权可能涉及对话和提示词。请只选择你信任的服务器和插件。")
                            .foregroundStyle(appearance.sealAccent)
                    }
                    Button("保存授权") {
                        if let data = try? JSONEncoder().encode(grant) { stored = data }
                        pending = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("核对插件服务授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { pending = nil }
                }
            }
        }
    }

    var body: some View {
        pluginService
        StoryTavernExtrasCard(appearance: appearance)
    }

    private var pluginService: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("让已启用的本地扩展在剧场请求你指定的服务器插件。授权适用于各局，每次连接仍需你逐次核对目标和正文。保存设置不会发起请求。")
                if let active {
                    Text("已授权的目标").font(.footnote.bold())
                    Text(verbatim: summary(active))
                        .font(.footnote.monospaced()).textSelection(.enabled)
                    Button("撤销全部路径授权", role: .destructive) {
                        stored = Data()
                        endpoint = ""
                        routes = ""
                        csrf = false
                        contextRoute = nil
                    }
                }
                if !allowNetwork { Text("外部联网已关闭。启用前不会连接。").foregroundStyle(appearance.sealAccent) }
                TextField("自用服务器 HTTP 或 HTTPS 站点地址", text: Binding(
                    get: { endpoint }, set: { endpoint = $0; contextRoute = nil }
                ))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("story.tavern.service.endpoint")
                Group {
                    Text("每行写一条 GET 或 POST。问号后只写可选参数名，用 & 分隔，不填写值。每个方法和路径只写一次，参数名不接受通配符、凭据或聊天字段。")
                    Text(verbatim: "GET /api/plugins/demo/list?offset&lang\nPOST /api/plugins/demo/check?lang")
                        .font(.footnote.monospaced()).textSelection(.enabled)
                    TextField("GET /api/plugins/example/status", text: Binding(
                        get: { routes }, set: { routes = $0; contextRoute = nil }
                    ), axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).font(.footnote.monospaced())
                        .accessibilityIdentifier("story.tavern.service.routes")
                    if !endpoint.isEmpty && !routes.isEmpty && draft == nil {
                        Text("请检查站点、重复路径和参数名。参数名仅可使用英文字母、数字、点、下划线和短横线。")
                            .foregroundStyle(appearance.sealAccent)
                    }
                }
                contextPicker
                Toggle("POST 前从同站点获取 /csrf-token", isOn: $csrf)
                Text("不会附加聊天、原书、原站登录状态或模型密钥。只有本次同意的插件请求会发送，响应会返回本地脚本。需要账号登录、流式传输或其他接口时，请使用独立网页。")
                Button(active == nil ? "核对并授权路径" : "核对并替换授权") { pending = draft }
                    .disabled(draft == nil)
                    .accessibilityIdentifier("story.tavern.service.approve")
            }
            .font(.footnote)
            .padding(.top, 10)
        } label: {
            Label(active == nil ? "服务器插件互通 · 未授权" : "服务器插件互通 · 逐次确认", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            guard let active, endpoint.isEmpty else { return }
            endpoint = active.endpoint
            routes = active.routes.joined(separator: "\n")
            csrf = active.fetchCSRF
            contextRoute = active.contextRoute
        }
        .sheet(item: $pending) { grant in review(grant) }
    }
}

@MainActor
private struct StoryTavernExtrasCard: View {
    let appearance: LibraryAppearance
    @ObservedObject private var connection = StoryTavernExtrasConnection.shared
    @AppStorage(StoryPluginBridgeSettings.allowExternalNetworkKey) private var allowNetwork = true
    @State private var endpoint = ""
    @State private var routes = ""
    @State private var contextRoute: String?
    @State private var pending: StoryTavernService.Grant?

    init(appearance: LibraryAppearance) {
        self.appearance = appearance
    }

    private var draft: StoryTavernService.Grant? {
        .init(endpoint: endpoint, routes: routes, fetchCSRF: false, contextRoute: contextRoute, isExtras: true)
    }

    private var status: String {
        if connection.checking { return "正在探测" }
        if let current = connection.current { return "已连接 · \(current.modules.count) 个模块" }
        return "未连接"
    }

    @ViewBuilder private var connectionInfo: some View {
        if let target = connection.target {
            Text(verbatim: target.endpoint + "\n" + target.routes.joined(separator: "\n"))
                .font(.footnote.monospaced()).textSelection(.enabled)
            if let route = target.contextRoute {
                Text(verbatim: "可申请发送聊天或提示词的路径\n" + route).foregroundStyle(appearance.sealAccent)
            }
        }
        if connection.checking {
            ProgressView("正在读取 /api/modules")
        } else if let active = connection.current {
            Text(verbatim: active.modules.isEmpty ? "服务没有公布可用模块" : active.modules.joined(separator: "、"))
                .textSelection(.enabled)
        }
        if let issue = connection.errorMessage { Text(issue).foregroundStyle(appearance.sealAccent) }
        if connection.checking || connection.connected != nil {
            Button(connection.checking ? "取消探测" : "断开 Extras") { connection.disconnect() }
                .accessibilityIdentifier("story.tavern.extras.disconnect")
        }
        if connection.target != nil {
            Button("清除 Extras 站点和路径", role: .destructive) {
                connection.disconnect(forget: true)
                endpoint = ""
                routes = ""
                contextRoute = nil
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("填入自用 Extras 根地址。首次可只探测模块，按需另写允许申请的路径，每行一条。")
            TextField("HTTP 或 HTTPS 站点，可含端口", text: Binding(
                get: { endpoint }, set: { endpoint = $0; contextRoute = nil }
            ))
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("story.tavern.extras.endpoint")
            Text(verbatim: "POST /api/classify\nPOST /api/summarize")
                .font(.footnote.monospaced()).foregroundStyle(appearance.secondary)
            TextField("可选路径，问号后仅填写允许的查询参数名", text: Binding(
                get: { routes }, set: { routes = $0; contextRoute = nil }
            ), axis: .vertical)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .textFieldStyle(.roundedBorder).font(.footnote.monospaced())
            .accessibilityIdentifier("story.tavern.extras.routes")
            let choices = draft?.routes.filter { $0.hasPrefix("POST ") } ?? []
            Picker("聊天或提示词正文", selection: $contextRoute) {
                Text("不允许").tag(Optional<String>.none)
                ForEach(choices, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
            }
            .disabled(choices.isEmpty)
            .pickerStyle(.menu)
            Text("需要提交 text 等正文字段时请选择对应的 POST 路径。每次请求均需核对目标和内容。本功能不提供登录态或密钥。")
            if !endpoint.isEmpty && draft == nil {
                Text("请使用根地址和准确的 GET 或 POST 路径，检查重复声明、参数名和特殊字符。")
                    .foregroundStyle(appearance.sealAccent)
            }
            if !allowNetwork { Text("启用外部联网后才可连接 Extras。").foregroundStyle(appearance.sealAccent) }
            Button("核对站点与探测请求") { pending = draft }
                .disabled(!allowNetwork || draft == nil || connection.checking)
                .accessibilityIdentifier("story.tavern.extras.review")
        }
    }

    private func review(_ grant: StoryTavernService.Grant) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("这次仅读取模块列表，不附带正文或凭据。启用的本地脚本将能读取站点地址和模块名。")
                    Text(verbatim: "GET " + (grant.modulesURL?.absoluteString ?? ""))
                        .font(.footnote.monospaced()).textSelection(.enabled)
                    if grant.endpoint.lowercased().hasPrefix("http:") {
                        Text("HTTP 连接没有加密。").foregroundStyle(appearance.sealAccent)
                    }
                    Text("连接后，已启用且依赖满足的插件可运行。以下路径适用于各局，插件每次申请访问仍须单独确认。")
                    Text(verbatim: grant.routes.joined(separator: "\n")).font(.footnote.monospaced())
                    if let route = grant.contextRoute {
                        Text(verbatim: "允许申请提交聊天或提示词\n" + route).foregroundStyle(appearance.sealAccent)
                    } else { Text("不允许提交聊天或提示词字段。") }
                    Text("将保存站点与路径并断开先前连接。断开或应用重启后需手动重新探测。")
                    Button("同意本次 GET 并连接") {
                        pending = nil
                        connection.connectAfterReview(grant)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!allowNetwork || grant.modulesURL == nil || connection.checking)
                    .accessibilityIdentifier("story.tavern.extras.probe")
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("确认 Extras 连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { pending = nil } }
            }
        }
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                connectionInfo
                controls
            }
            .font(.footnote)
            .padding(.top, 10)
        } label: {
            Label("Extras · \(status)", systemImage: "network")
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            guard let saved = connection.target, endpoint.isEmpty else { return }
            endpoint = saved.endpoint
            routes = saved.routes.filter { $0 != "GET /api/modules" }.joined(separator: "\n")
            contextRoute = saved.contextRoute
        }
        .onChange(of: allowNetwork) { if !$0 { connection.disconnect() } }
        .sheet(item: $pending) { grant in review(grant) }
    }
}
