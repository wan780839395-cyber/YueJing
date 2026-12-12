import CoreFoundation
import Foundation
import ReaderDomain

/// An extension can edit only the active preset's visible prompt group.
/// Saving a different preset or creating a new one requires the native editor.
struct StoryTavernPresetWrite {
    static let committed = #"{"saved":true,"pending":false}"#
    static let deferred = #"{"saved":false,"pending":true}"#
    static let failure = "当前预设已变化或无法保存。请重新打开后核对条目。"
    let order: [[String: Any]]
    let prompts: [[String: Any]]

    init?(_ input: [String: Any], version: StoryPresetVersion) {
        guard let name = input["name"] as? String,
              ["", "current", "in_use", version.summary.name].contains(name),
              let order = input["order"] as? [[String: Any]],
              let prompts = input["prompts"] as? [[String: Any]], !prompts.isEmpty || !order.isEmpty else { return nil }
        func identifiers(_ items: [[String: Any]]) -> Set<String> {
            Set(items.compactMap { ($0["identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })
        }
        let keys = identifiers(prompts)
        let sequence = identifiers(order)
        guard keys.count == prompts.count, sequence.count == order.count,
              sequence.isSubset(of: keys.union(version.entries.map(\.identifier))) else { return nil }
        self.order = order
        self.prompts = prompts
    }

    static func persist(_ snapshot: StoryPresetVersion, replacing original: StoryPresetVersion,
                        service: LibraryService) async throws -> StoryPresetVersion {
        if snapshot != original { return try await service.editStoryPreset(snapshot, replacing: original) }
        // A preceding queued edit could have failed. Never report a local
        // no-op as saved without confirming the exact version in storage.
        try Task.checkCancellation()
        guard try await service.store.storyPreset(id: original.summary.id) == original else {
            throw StoryPresetStorageError.changed
        }
        return original
    }
}

/// Each document edits the exact chat tip it was shown. The revision is
/// opaque to JS. A delayed write cannot adopt a new tip just because another
/// surface replaced the page's snapshot while the write was in flight.
@MainActor
final class StoryTavernMetadataPage {
    private static var observers: [ObjectIdentifier: @MainActor (StoryTavernChatMetadata) -> Bool] = [:]
    private var snapshot: StoryTavernChatMetadata?
    private var revision = UUID().uuidString

    func transcriptBaseline(sessionID: UUID, revision requested: String) -> StoryTavernChatMetadata? {
        guard let snapshot, snapshot.sessionID == sessionID, requested == revision else { return nil }
        return snapshot
    }

    func observe(_ receive: @escaping @MainActor (StoryTavernChatMetadata) -> Void) {
        Self.observers[ObjectIdentifier(self)] = { [weak self] updated in
            guard self != nil else { return false }
            receive(updated)
            return true
        }
    }

    func detach() {
        Self.observers.removeValue(forKey: ObjectIdentifier(self))
        replace(nil)
    }

    func publish(_ committed: StoryTavernChatMetadata) {
        for (key, receive) in Self.observers where key != ObjectIdentifier(self) && !receive(committed) {
            Self.observers.removeValue(forKey: key)
        }
    }

    @discardableResult
    func replace(_ next: StoryTavernChatMetadata?, renewRevision: Bool = false) -> Bool {
        guard renewRevision || snapshot != next else { return false }
        snapshot = next
        revision = UUID().uuidString
        return true
    }

    func refresh(service: LibraryService?, sessionID: UUID, workspace: StoryTavernHookWorkspace? = nil) async {
        if let workspace {
            replace(workspace.sessionID == sessionID && !workspace.isSealed ? workspace.metadata : nil)
            return
        }
        guard let service else { replace(nil); return }
        let previous = revision
        let next = try? await service.store.storyTavernMetadata(sessionID: sessionID)
        guard !Task.isCancelled, revision == previous else { return }
        replace(next)
    }

    var projection: [String: String] {
        guard let snapshot else { return ["revision": "", "json": "{}"] }
        return ["revision": revision, "json": String(decoding: snapshot.json, as: UTF8.self)]
    }

    var script: String {
        "window.__yjReceiveMetadata?.(\(StoryTavernBrowserRuntime.payload(projection))); void 0;"
    }

    func save(_ message: [String: Any], sessionID: UUID, service: LibraryService?,
              workspace: StoryTavernHookWorkspace? = nil) async -> (saved: Bool, json: String) {
        @MainActor func reply(_ saved: Bool) -> (Bool, String) {
            (saved, StoryTavernBrowserRuntime.payload(["saved": saved, "metadata": projection] as [String: Any]))
        }
        guard !Task.isCancelled, let expected = snapshot, expected.sessionID == sessionID,
              let token = message["revision"] as? String, token == revision,
              let raw = message["json"] as? String else { return reply(false) }
        let data = Data(raw.utf8)
        do {
            let updated: StoryTavernChatMetadata
            if let workspace {
                guard workspace.sessionID == sessionID, !workspace.isSealed else { return reply(false) }
                updated = try workspace.saveMetadata(data, replacing: expected)
            } else {
                guard let service else { return reply(false) }
                updated = try await service.store.saveStoryTavernMetadata(data, replacing: expected)
            }
            guard !Task.isCancelled, token == revision else { return reply(false) }
            if replace(updated), workspace == nil { publish(updated) }
            return reply(true)
        } catch {
            if !Task.isCancelled, revision == token {
                await refresh(service: service, sessionID: sessionID, workspace: workspace)
            }
            return reply(false)
        }
    }
}

/// Approval remains native, document-bound and single use. Script-provided
/// "silent" flags cannot replace a review of the actual stored row.
@MainActor
final class StoryWorldbookApprovals {
    typealias Target = StoryTavernWorldbookBridge.Deletion
    private var reviewed: [String: Target] = [:]
    private var waiting = Set<UUID>()

    func discard() {
        reviewed.removeAll()
        let requests = waiting
        waiting.removeAll()
        for id in requests { StoryHostPopupCenter.shared.cancelRequest(id) }
    }

    func review(_ target: Target, session: StorySession, interactive: Bool,
                current: @MainActor () -> Bool) async -> String? {
        let request = UUID()
        waiting.insert(request)
        let row = target.original
        let message = """
        本局 \(session.bookTitle) · \(session.characterName)
        世界书 \(target.name)
        条目 UID \(target.uid)
        版本 \(target.revision)
        标题 \(row.triggers?.label ?? "")

        \(row.content)
        """
        let accepted: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: request, sessionID: session.id, presentWhenInteractive: interactive,
                    title: "允许删除此条目？", message: message, kind: .worldbook,
                    defaultInput: "", okTitle: "仅允许这一次", cancelTitle: "保留"
                ) { ok, _ in continuation.resume(returning: ok) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(request) }
        }
        guard waiting.remove(request) != nil, accepted, !Task.isCancelled, current() else { return nil }
        let token = UUID().uuidString
        reviewed[token] = target
        return token
    }

    func take(_ tokens: [String]) throws -> [Target] {
        try tokens.map { token in
            guard let target = reviewed.removeValue(forKey: token) else { throw StoryTavernWorldbookBridge.Failure.stale }
            return target
        }
    }

    func confirmPrimary(_ review: StoryPluginWorldbookBinding, sessionID: UUID) async -> Bool {
        let request = UUID()
        waiting.insert(request)
        let accepted: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: request, sessionID: sessionID, presentWhenInteractive: true,
                    title: "核对讲者主书", message: review.message, kind: .speakerBook,
                    defaultInput: "", okTitle: "仅在本局绑定", cancelTitle: "不修改"
                ) { ok, _ in continuation.resume(returning: ok) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(request) }
        }
        return waiting.remove(request) != nil && accepted && !Task.isCancelled
    }
}

/// Both the resident web view and the task inspector install this exact runtime.
/// The installer receives already-approved entry points and no API credentials.
enum StoryTavernBrowserRuntime {
    enum ConfigurationError: Error { case unavailable }

    // On WebKit versions that treat a custom-scheme script as mixed content
    // under HTTPS, the load can fail before the scheme handler is called.
    // Use the registered scheme for a mounted page, with a separate host from
    // ://bundle/ so package documents don't inherit the main frame's origin.
    static func pageAddress(hasBundles: Bool) -> String {
        hasBundles ? "\(StoryTavernBundleMount.scheme)://localhost/" : "https://localhost/"
    }

    /// Block direct browser subresources as well as native proxy requests when the
    /// user turns external access off. Bundled modules never need outbound access.
    static func networkPolicy(allowExternal: Bool, hasBundles: Bool = false) -> String {
        if allowExternal && hasBundles {
            // Retain the HTTPS document's restriction on insecure active content.
            // The native transport still applies the user's own network grants.
            return #"<meta http-equiv="Content-Security-Policy" content="default-src https: blob: data: yuejing-st:; script-src 'unsafe-inline' 'unsafe-eval' https: blob: data: yuejing-st:; style-src 'unsafe-inline' https: blob: data: yuejing-st:; connect-src https: wss: blob: data: yuejing-st:; form-action https:; base-uri 'none'">"#
        }
        if allowExternal { return "" }
        return #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob: yuejing-st:; worker-src blob:; style-src 'unsafe-inline' blob: yuejing-st:; img-src data: blob: yuejing-st:; font-src data: blob: yuejing-st:; media-src data: blob:; connect-src 'none'; form-action 'none'; base-uri 'none'">"#
    }

    static func permitsChildNavigation(to url: URL?, externalOnBoot: Bool) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "about" { return ["about:blank", "about:srcdoc"].contains(url.absoluteString.lowercased()) }
        if scheme == "blob" || scheme == "data" || scheme == "yuejing-st" { return true }
        return externalOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
            && ["https", "http"].contains(scheme) && url.host != nil && url.user == nil && url.password == nil
    }
    static func payload(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let bytes = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
    }

    @MainActor static func configuration(preset: StoryPresetVersion, sessionID: UUID, automatic: Bool,
                              scriptState: [String: [String: Any]]? = nil, rewinding: Bool = false,
                              deferSetup: Bool = false, quickReplies: Data? = nil) -> String {
        let enabled = automatic && StoryCustomScheduledTaskStore.isMasterEnabled()
        let state = scriptState ?? StoryTavernScriptState.load(sessionID)
        let key = variableKey(preset: preset, scope: "presetData", id: preset.summary.id)
        var extras: [String: Any] = [:]
        if let active = StoryTavernExtrasConnection.shared.current {
            extras = ["id": active.id.uuidString, "apiUrl": active.grant.endpoint, "modules": active.modules]
        }
        let shared = quickReplies.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        return payload([
            "quickReplies": shared,
            "session": sessionID.uuidString, "preset": preset.summary.id, "automatic": enabled, "manual": !automatic,
            "extras": extras,
            "toolMode": StoryTavernToolModeSettings.isEnabled(),
            "rewinding": rewinding, "deferSetup": deferSetup,
            "presetVariables": state[key] ?? StoryTavernHostData.object(preset.helperVariablesJSON),
            "bindings": enabled ? StoryTavernHostData.object(preset.toolBindingsJSON) : [:],
            "processors": enabled ? StoryTavernHostData.object(preset.spresetJSON) : [:]
        ] as [String: Any])
    }

    static func variableKey(preset: StoryPresetVersion, scope: String, id: String) -> String {
        let owner = scope == "preset" || scope == "presetData" ? preset.summary.id : ""
        return payload([owner, scope, id])
    }

    static func sharedKey(_ name: String, duringRewindOf sessionID: UUID) -> Bool {
        StoryGlobalVariablesStore.sharedKey(name, duringRewindOf: sessionID)
    }

    /// Extension settings are untyped. A fresh rewind page may see shared
    /// switches, never an extension's unversioned chat cache or task payload.
    static func sharedSwitches(_ object: [String: Any], duringRewindOf sessionID: UUID) -> [String: Any] {
        var result: [String: Any] = [:]
        for (name, value) in object where sharedKey(name, duringRewindOf: sessionID) {
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                result[name] = number.boolValue
            } else if let child = value as? [String: Any] {
                let flags = sharedSwitches(child, duringRewindOf: sessionID)
                if !flags.isEmpty { result[name] = flags }
            }
        }
        return result
    }

    private static func visibleBooks(_ service: LibraryService, sessionID: UUID, session: StorySession?) async throws -> [StoryWorldBookRecord] {
        try await service.store.applicableStoryWorldBookEntries(sessionID: sessionID, for: session)
    }

    // Script IDs have structured array keys. This binding is branch state
    // outside their namespace, including when a new book has no entries yet.
    private static let chatBookKey = "yuejing.worldbook.chat"
    private static let localBookKey = "yuejing.worldbook.local"

    @MainActor private static func bookBridge(rows: [StoryWorldBookRecord], sessionID: UUID,
                                               workspace: StoryTavernHookWorkspace?) -> StoryTavernWorldbookBridge {
        let store = workspace?.scriptState ?? StoryTavernScriptState.load(sessionID)
        return StoryTavernWorldbookBridge(
            records: rows, sessionID: sessionID,
            legacyGroups: workspace?.rewinding == true ? [:] : StoryWorldBookGroupSettings.loadMap(),
            chatBinding: store[chatBookKey]?["name"] as? String,
            localBooks: store[localBookKey]?["names"] as? [String] ?? []
        )
    }

    @MainActor static func catalog(_ service: LibraryService?, sessionID: UUID, character: String,
                                   preset: StoryPresetVersion? = nil, session: StorySession? = nil,
                                   workspace: StoryTavernHookWorkspace? = nil,
                                   cardAccess: StoryCardExtensionAccess? = nil) async -> String {
        let card = session?.speakerCard
        var rows = [StoryWorldBookRecord]()
        var native: [StoryRegexRecord]?
        if let workspace {
            guard workspace.sessionID == sessionID, !workspace.isSealed else { return "{}" }
            rows = workspace.entries
            native = workspace.rules
        } else if let service {
            guard let current = try? await visibleBooks(service, sessionID: sessionID, session: session) else { return "{}" }
            rows = current
            if preset != nil { native = try? await service.storyRegexRules(sessionID: sessionID) }
        } else { return "{}" }
        let bridge = bookBridge(rows: rows, sessionID: sessionID, workspace: workspace)
        var output: [String: Any] = bridge.catalog(character: card?.sourceCharacterName ?? session?.characterName ?? character)
        output["confirmedChatBinding"] = bridge.chatBinding
        output["personaDescription"] = session?.personaText ?? ""
        if let access = cardAccess, let session, !access.modes.isEmpty, session.id == sessionID,
           access == StoryCardExtensionAccess(session: session) {
            do {
                var original: [String: Data] = [:]
                if let id = access.sourceID {
                    let state = workspace?.scriptState ?? StoryTavernScriptState.load(sessionID)
                    let keys = Set(access.modes.keys.filter { state[access.stateKey($0)] == nil })
                    if !keys.isEmpty {
                        original = try await StoryCharacterCardArchive.shared.extensionFields(id: id, only: keys)
                    }
                }
                try Task.checkCancellation()
                guard workspace?.isSealed != true, access == StoryCardExtensionAccess(session: session) else { return "{}" }
                let state = workspace?.scriptState ?? StoryTavernScriptState.load(sessionID)
                output["cardSharing"] = try access.projection(original: original, state: state)
            } catch { output["cardSharingUnavailable"] = true }
        }
        if let access = cardAccess, let session, access.sharesPortrait, let id = access.sourceID,
           session.id == sessionID, access == StoryCardExtensionAccess(session: session) {
            // Match the native 44 pt badge at 3x. Never pass the original
            // card file, which can include scripts and unrelated metadata.
            let thumbnail = try? await StoryCharacterCardArchive.shared.portrait(id: id, pixels: 132)
            guard !Task.isCancelled, workspace?.isSealed != true,
                  access == StoryCardExtensionAccess(session: session) else { return "{}" }
            if let thumbnail {
                output["portrait"] = ["avatar": access.memberID.uuidString + ".png",
                                      "data": "data:image/png;base64," + thumbnail.base64EncodedString()]
            } else { output["portraitUnavailable"] = true }
        }
        if let cast = session?.profile?.cast, let speakerID = session?.speakerID {
            output["speakerBookAvatar"] = speakerID.uuidString + ".png"
            output["cast"] = cast.presentMembers.map { member -> [String: Any] in
                ["name": member.card.promptName, "avatar": member.id.uuidString + ".png", "speaker": member.id == speakerID]
            }
        }
        if let preset {
            output["presetRegexes"] = StoryTavernRegexBridge.imported(preset.regexRules, scope: "preset")
            if let native {
                let regex = StoryTavernRegexBridge(records: native, sessionID: sessionID)
                output["nativeRegexes"] = regex.rows
                output["regexRevision"] = regex.revision
            }
        }
        if let card {
            output["sourceCharacter"] = card.sourceCharacterName ?? character
            output["cardRegexes"] = StoryTavernRegexBridge.imported(card.regexRules, scope: "character")
            if let session, session.id == sessionID,
               let edit = await StoryCharacterRegexEdit.capture(session) {
                guard !Task.isCancelled, workspace?.isSealed != true else { return "{}" }
                output["cardRegexAccess"] = edit.access
            }
            // No original bytes, embedded book, helper code or author notes.
            output["card"] = [
                "name": character, "description": card.description, "personality": card.personality,
                "scenario": card.scenario, "first_mes": card.firstMessage, "mes_example": card.mesExample,
                "alternate_greetings": card.alternateGreetings, "tags": card.tags ?? []
            ] as [String: Any]
        }
        return payload(output)
    }

    @MainActor static func speakerBookReview(
        _ request: [String: Any], service: LibraryService, session: StorySession
    ) async throws -> StoryPluginWorldbookBinding {
        guard Set(request.keys).isSubset(of: ["type", "callId", "pageID", "session", "avatar", "name", "previous"]),
              let speaker = session.speakerID, let name = request["name"] as? String,
              let previous = request["previous"] as? String,
              request["avatar"] as? String == speaker.uuidString + ".png",
              request["session"] as? String == session.id.uuidString else { throw ConfigurationError.unavailable }
        let rows = try await visibleBooks(service, sessionID: session.id, session: session)
        try Task.checkCancellation()
        let bridge = bookBridge(rows: rows, sessionID: session.id, workspace: nil)
        return try StoryPluginWorldbookBinding(bridge: bridge, session: session, name: name, replacing: previous)
    }

    @MainActor static func worldbook(_ service: LibraryService?, sessionID: UUID, name: String,
                                     entries: [[String: Any]]?, session: StorySession? = nil,
                                     workspace: StoryTavernHookWorkspace? = nil, bindChatBook: Bool = false,
                                     request: [String: Any] = [:], approvals: StoryWorldbookApprovals? = nil,
                                     interactive: Bool = false,
                                     isCurrent: @MainActor () -> Bool = { true }) async -> (json: String, error: String?) {
        guard let service else { return ("null", "世界书服务不可用") }
        do {
            let rows: [StoryWorldBookRecord]
            if let workspace {
                guard workspace.sessionID == sessionID, !workspace.isSealed else { throw ConfigurationError.unavailable }
                rows = workspace.entries
            } else {
                rows = try await visibleBooks(service, sessionID: sessionID, session: session)
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw ConfigurationError.unavailable }
            let bridge = bookBridge(rows: rows, sessionID: sessionID, workspace: workspace)
            if bridge.hasNameConflict(name), (request["type"] as? String) != "previewWorldbook" {
                return ("null", "此书名对应不同归属，请使用带范围的书名查阅，或在工坊改名。")
            }
            switch request["type"] as? String {
            case "createLocalWorldbook":
                let names = try bridge.creatingLocalBook(name)
                if let workspace { try workspace.saveScriptData(["names": names], key: localBookKey) }
                else { try StoryTavernScriptState.save(["names": names], key: localBookKey, sessionID: sessionID) }
                return (payload(["name": name]), nil)
            case "previewWorldbook":
                guard let session, let names = request["names"] as? [String],
                      let chat = request["chat"] as? [String], let budget = request["budget"] as? Int,
                      let scan = request["scan"] as? [String: String] else { throw ConfigurationError.unavailable }
                let hits = try await bridge.preview(session: session, names: names, newestFirst: chat,
                                                    tokenBudget: budget, scan: scan)
                guard !Task.isCancelled, isCurrent(), workspace?.isSealed != true else { throw CancellationError() }
                return (String(decoding: hits, as: UTF8.self), nil)
            case "reviewWorldbookDeletion":
                guard workspace == nil, let session, let approvals,
                      let id = request["id"] as? String, let uid = request["uid"] as? Int,
                      let revision = request["revision"] as? String else { throw ConfigurationError.unavailable }
                let target = try bridge.deletion(name: name, id: id, uid: uid, revision: revision)
                guard let token = await approvals.review(target, session: session, interactive: interactive,
                                                         current: isCurrent) else { return ("false", nil) }
                return (payload(["approval": token]), nil)
            default: break
            }
            if bindChatBook {
                guard entries == nil, bridge.canBindChatBook(name) else {
                    return ("null", "当前聊天已绑定其他世界书或书名不可用。")
                }
                if let workspace { try workspace.saveScriptData(["name": name], key: chatBookKey) }
                else { try StoryTavernScriptState.save(["name": name], key: chatBookKey, sessionID: sessionID) }
                let saved = bookBridge(rows: rows, sessionID: sessionID, workspace: workspace)
                guard saved.chatBinding == name else { throw ConfigurationError.unavailable }
                return (payload(["name": name]), nil)
            }
            guard let entries else { return (payload(bridge.entries(name)), nil) }
            var deleting: [StoryTavernWorldbookBridge.Deletion] = []
            if let tokens = request["deleteApprovals"] {
                guard workspace == nil, let approvals, let keys = tokens as? [String], !keys.isEmpty else {
                    throw ConfigurationError.unavailable
                }
                deleting = try approvals.take(keys)
            }
            let changes = try bridge.changes(entries, name: name, deleting: deleting)
            if !changes.rows.isEmpty || !deleting.isEmpty {
                try Task.checkCancellation()
                if let workspace {
                    try workspace.saveEntries(changes.rows, originals: changes.originals)
                } else {
                    try await service.store.saveTavernWorldBookChanges(
                        changes.rows, originals: changes.originals, sessionID: sessionID, for: session, deleting: deleting
                    )
                }
            }
            return ("true", nil)
        } catch StoryTavernWorldbookBridge.Failure.globalReadOnly {
            return ("null", "全局世界书仅可读取，请在工坊编辑")
        } catch {
            return ("null", "世界书读写失败，请刷新重试")
        }
    }

    @MainActor static func saveScriptData(_ dict: [String: Any], sessionID: UUID, preset: StoryPresetVersion,
                                          cardScope: String? = nil, workspace: StoryTavernHookWorkspace? = nil) throws {
        guard let scope = dict["scope"] as? String, let id = dict["id"] as? String,
              let values = dict["variables"] as? [String: Any] else { return }
        let key: String
        if scope == "card" {
            guard let scoped = StoryTavernScriptState.cardKey(scriptID: id, scope: cardScope) else {
                throw ConfigurationError.unavailable
            }
            key = scoped
        } else {
            key = variableKey(preset: preset, scope: scope, id: id)
        }
        if let workspace {
            guard workspace.sessionID == sessionID else { throw ConfigurationError.unavailable }
            try workspace.saveScriptData(values, key: key)
        } else {
            try StoryTavernScriptState.save(values, key: key, sessionID: sessionID)
        }
    }

    static func issue(_ kind: String?) -> String {
        switch kind {
        case "binding": "该任务尚未授权本机模型"
        case "library": "共享库加载失败或未提供指定导出。请核对浏览器版本、文件格式与导出名。"
        case "dependency": "缺少已启用的扩展依赖，或存在循环依赖"
        case "extras": "缺少此扩展要求的 Extras 服务模块，同名本地扩展无法替代。"
        case "lifecycle": "扩展声明的生命周期函数不存在或执行失败。"
        case "lifecycleTimeout": "扩展生命周期函数等待超过 5 秒，已继续加载其他扩展。"
        case "lifecycleStale": "扩展安装或授权已变化，未执行旧页面中的初始化操作。"
        case "asset": "部分扩展模板或静态资源未安装，相关面板可能无法显示"
        case "worker": "插件的后台脚本未能启动或运行，请检查包内入口、模块依赖和当前 WebKit 的 Worker 支持。"
        case "portrait": "当前角色卡没有可用的本机头像，已改用默认图标。"
        case "interceptor": "未找到清单声明的拦截器，或拦截器运行失败"
        case "command": "此快捷命令尚无宿主处理器"
        case "macro": "插件宏执行异常。旧版宏失败时可能返回空文本。"
        case "load": "扩展入口或任务脚本加载失败"
        case "tool": "工具注册或执行失败"
        case "request": "请求处理脚本失败，已停止本次请求"
        case "output", "formatter": "响应处理或工具格式化失败"
        case "event": "事件监听器执行失败"
        case "regex": "宿主页不能解释一条正则规则，已保留原文"
        case "iframe": "助手子页面不可用，已改用共享宿主页"
        case "gzip": "压缩助手无法初始化。请检查子页、gzip 与流式读取支持，或助手是否已授权。"
        case "worldbookRefresh": "世界书已保存，宿主页刷新失败"
        case "worldbookEditor": "已请求同步世界书缓存。打开原版世界书编辑器需在酒馆中操作。"
        case "cardFields": "角色卡插件数据未能读取或保存，请核对原卡、讲者与字段权限"
        case "state": "脚本变量保存失败"
        case "messageState": "消息变量未保存，消息可能已被其他页面修改。"
        case "hearing": "该幕包含当前成员未亲历的消息，脚本不能改写原话或消息变量。"
        case "metadata": "聊天扩展数据未保存，可能已被其他页面修改。请核对当前内容后再操作。"
        case "storage": "插件设置未保存。可能有其他页面改了同一项，或存储不可用。已保留原数据，请重新打开后核对。"
        case "pendingText": "待发送内容仅能在生成前修改，且不能清空。"
        case "rewind": "重抽时历史消息、预设和正则只读。请在剧场或工坊单独编辑。"
        default: "宿主任务执行失败"
        }
    }

    @MainActor static func recordEvent(_ dict: [String: Any], sessionID: UUID) {
        guard let fired = dict["listeners"] as? Int, fired > 0,
              let failed = dict["failed"] as? Int, (0...fired).contains(failed) else { return }
        let event = dict["event"] as? String ?? ""
        let phase: StoryPluginExecutionEntry.Phase
        let label: String
        switch event {
        case "app_initialized", "app_ready", "chat_changed", "preset_changed", "oai_preset_changed_after", "settings_updated",
             "extension_install", "extension_update", "extension_enable", "extension_activate":
            phase = .chatChanged
            label = event
        case "stream_token_received": return // An event per update must not produce a durable log per token.
        case "message_sent", "user_message_rendered", "generation_started", "generation_after_commands",
             "generate_before_combine_prompts", "world_info_activated", "worldinfo_updated", "worldinfo_settings_updated",
             "chat_completion_prompt_ready", "generate_after_data", "chat_completion_settings_ready":
            phase = .preGeneration
            label = event
        case "message_received", "character_message_rendered", "generation_ended", "message_swiped",
             "message_edited", "message_updated", "message_deleted":
            phase = .postReply
            label = event
        default:
            phase = .scriptButton
            label = "自定义事件"
        }
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "host-event", pluginName: "宿主事件",
            phase: phase, engine: .wkWebViewHost, status: failed > 0 ? .failed : .effective,
            detailSummary: "\(label) · 已完成 \(fired - failed) 个回调，失败 \(failed) 个"
        ))
    }

    static func task(_ id: String, scope: String, preset: StoryPresetVersion?, sessionID: UUID) -> StoryPresetScheduledTask? {
        guard !id.isEmpty else { return nil }
        return StoryTavernHostPlan.entries(preset: preset, sessionID: sessionID).first {
            $0.scope == scope && $0.task.id == id
        }?.task
    }

    static func unpackHelper(_ bytes: String, task: StoryPresetScheduledTask?, source: String,
                             scope: String, presetID: String?, sessionID: UUID,
                             service: LibraryService?, automatic: Bool) async -> String {
        func allowed(_ mounted: StoryPresetScheduledTask) async -> Bool {
            let tasks: [StoryPresetScheduledTask]
            switch scope {
            case "preset":
                guard let service, let presetID,
                      let live = try? await service.store.storyPreset(id: presetID) else { return false }
                tasks = live.scheduledTasks
            case "global": tasks = StoryCustomScheduledTaskStore.load(scope: .global)
            case "character": tasks = StoryCustomScheduledTaskStore.load(scope: .character(sessionID))
            default: return false
            }
            guard !Task.isCancelled, let live = tasks.first(where: { $0.id.utf8.elementsEqual(mounted.id.utf8) }),
                  !live.disabled, live.helperScriptJSON == mounted.helperScriptJSON,
                  live.commands.utf8.elementsEqual(mounted.commands.utf8) else { return false }
            return !automatic || (StoryCustomScheduledTaskStore.isMasterEnabled() && live.autoRunsInBrowser)
        }
        guard let task, !task.disabled, task.usesBrowserHost, task.helperScriptJSON != nil,
              !Task.isCancelled, await allowed(task),
              let data = await StoryTavernHelperGzip.unpackEmbedded(bytes, in: source),
              await allowed(task) else { return "null" }
        return payload(["data": data])
    }

    @MainActor static func recordHelperProbe(_ info: [String: Any], sessionID: UUID) -> String {
        let local = info["fallback"] as? Bool == true
        let missing = ["IndexedDB", "Worker", "SharedWorker", "WebCrypto"].filter { info[$0] as? Bool != true }
        var detail = local ? "子页 gzip 不可用，尝试本机解压已授权助手。" : "子页 gzip 合成探测通过。"
        if !missing.isEmpty { detail += "未检测到 " + missing.joined(separator: "、") + " 接口。" }
        detail += "仅检查环境，助手运行效果待确认。"
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "helper-runtime", pluginName: "压缩助手环境",
            phase: .scriptButton, engine: .wkWebViewHost, status: .noOp, detailSummary: detail
        ))
        return local || !missing.isEmpty ? detail : ""
    }

    static func approvedProfile(for task: StoryPresetScheduledTask, automatic: Bool) throws -> StoryModelConfiguration {
        guard !task.disabled, !task.requiresModelBinding ||
                (task.assignedProfileID != nil && (!automatic || task.automaticModelCallsAllowed)) else {
            throw ConfigurationError.unavailable
        }
        let selected: StoryModelConfiguration?
        if let id = task.assignedProfileID {
            selected = try StoryModelVault.loadConfiguration(forProfileID: id)
        } else {
            selected = try StoryModelVault.loadSummaryConfiguration() ?? StoryModelVault.load()
        }
        guard let selected else { throw ConfigurationError.unavailable }
        return selected
    }

    static let javascript = #"""
    window.__yjInstall = function(config, tasks, items, post, call) {
      'use strict';
      const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
      const helper = window.TavernHelper;
      const getContext = window.SillyTavern.getContext.bind(window.SillyTavern);
      const ctx = getContext(), events = ctx.eventSource, types = ctx.event_types || {};
      // The installer projects named ES imports to lexical bindings. Refresh
      // those imports from module getters, without searching script bodies
      // for references or passing a host object into extension callbacks.
      const bindingListeners=new Map(['this_chid','name1','name2','user_avatar','is_group_generating','online_status',
        'streamingProcessor','is_send_press','isChatSaving'].map(key=>[key,new Set()]));
      const refreshingBindings=new Set();
      const taskBindingStops=new Map();
      window.addEventListener?.('pagehide',event=>{
        if (event?.persisted) return;
        for (const listeners of bindingListeners.values()) listeners.clear();
        taskBindingStops.clear();
      },{once:true});
      function watchHostValue(key,read) {
        const listeners=bindingListeners.get(key);
        if (!listeners || typeof read!=='function') return;
        listeners.add(read);
        return ()=>listeners.delete(read);
      }
      window.__yjWatchHostValue=watchHostValue;
      function refreshHostBindings(...keys) {
        for (const key of keys) {
          const listeners=bindingListeners.get(key);
          if (!listeners?.size || refreshingBindings.has(key)) continue;
          refreshingBindings.add(key);
          try {for (const read of [...listeners]) {try {read();} catch (_) {}}}
          finally {refreshingBindings.delete(key);}
        }
      }
      // Extras is a distinct service. Neither package aliases nor globals
      // exported by other scripts can grant the host any Extras capabilities.
      const extras=(()=>{
        const e=config.extras;
        if (!e?.id || !Array.isArray(e.modules) || !e.modules.every(m=>typeof m==='string' && m.length)) return null;
        try {
          const url=new URL(e.apiUrl);
          if (!['https:','http:'].includes(url.protocol) || url.username || url.password || url.search || url.hash || url.pathname!=='/') return null;
          return Object.freeze({id:String(e.id),origin:url.origin,modules:Object.freeze(e.modules.slice())});
        } catch (_) {return null;}
      })();
      const extrasModules=extras?.modules ?? Object.freeze([]);
      const getApiUrl=()=>extras?.origin || '';
      Object.assign(types,{USER_MESSAGE_RENDERED:'user_message_rendered',STREAM_TOKEN_RECEIVED:'stream_token_received',
        EXTRAS_CONNECTED:'extras_connected',
        GENERATE_BEFORE_COMBINE_PROMPTS:'generate_before_combine_prompts',GENERATE_AFTER_DATA:'generate_after_data',
        WORLDINFO_SETTINGS_UPDATED:'worldinfo_settings_updated',
        WORLDINFO_UPDATED:'worldinfo_updated'});
      const installed = new Map(), registry = new Map(), commands = Object.create(null), interceptors = new Map();
      const activeTasks = new Set(), completed = new Map(), tools = new Map();
      const own = (a, k) => a != null && Object.prototype.hasOwnProperty.call(a,k);
      const copy = x => x == null ? x : JSON.parse(JSON.stringify(x));
      const stringify = v => v == null ? '' : typeof v === 'string' ? v : JSON.stringify(v);
      const report = (kind, id) => post({type:'runtimeIssue', kind, pluginID:String(id || 'host')});
      const readOnlyHistory=!!config.rewinding;
      function rejectRewindEdit() {
        report('rewind','host');
        throw new Error('History, presets and regexes are read-only during regeneration');
      }
      const contextKey = (scope,id) => [scope || 'preset', id].join(':');
      const processors = config.processors || {};
      function merge(out,patch) {
        if (!patch || typeof patch !== 'object') return out;
        for (const [key,value] of Object.entries(patch)) {
          if (key === '__proto__' || key === 'prototype' || key === 'constructor') continue;
          if (value && typeof value === 'object' && !Array.isArray(value)) {
            if (!out[key] || typeof out[key] !== 'object' || Array.isArray(out[key])) out[key] = {};
            merge(out[key],value);
          } else out[key] = copy(value);
        }
        return out;
      }

      // Script variables belong to an individual script. Never fall back to branch
      // globals for a missing, disabled or stale script identity.
      const trees = [];
      for (const item of tasks.concat(items)) {
        if (!item.helper || !item.id) continue;
        const meta = copy(item.helper), id = String(meta.id || item.id);
        // The current native switch supersedes the imported helper flag.
        // Older callers without an explicit switch keep the file's setting.
        const row = {...meta, id, type:'script', name:meta.name || item.name || id,
                     enabled: typeof item.disabled==='boolean' ? !item.disabled : meta.enabled !== false,
                     data:copy(item.savedData || meta.data || {}), scope:item.scope || 'preset'};
        trees.push(row);
        registry.set(contextKey(row.scope,id),row);
        if (row.enabled && row.button?.enabled !== false && Array.isArray(row.button?.buttons) &&
            (config.automatic !== false || !item.commands)) {
          helper.appendInexistentScriptButtons?.(row.button.buttons.filter(b=>b && b.visible !== false));
        }
      }
      const original = {...helper};
      if (!window.__stEventSource) {
        events.on = original.eventOn;
        events.emit = original.eventEmit;
      }
      const presetData = {data:copy(config.presetVariables || {}), id:config.preset, scope:'presetData'};
      const dictionary = value => !!value && typeof value==='object' && !Array.isArray(value);
      function sameJSON(a,b) {
        if (a===b) return true;
        if (!a || !b || typeof a!=='object' || typeof b!=='object' || Array.isArray(a)!==Array.isArray(b)) return false;
        const keys=Object.keys(a);
        return keys.length===Object.keys(b).length && keys.every(k=>own(b,k) && sameJSON(a[k],b[k]));
      }
      const metadata = {};
      const powerUser=ctx.powerUserSettings || {};
      powerUser.personas=Object.create(null);
      powerUser.persona_descriptions=Object.create(null);
      powerUser.persona_description=config.catalog?.personaDescription ?? powerUser.persona_description ?? '';
      const settings=ctx.extensionSettings || {};
      // Connection settings are native-only. Local extension preferences
      // cannot spoof a server, import credentials, or enable modules.
      Object.defineProperties(settings,{
        apiUrl:{get:getApiUrl,set(){},configurable:true,enumerable:false},
        apiKey:{get:()=>'',set(){},configurable:true,enumerable:false}
      });
      function readVariables(type) {return copy(original.getVariables?.({type}) || {});}
      function showValues(target,values,reserved) {
        for (const key of Object.keys(target)) if (!reserved?.has(key) && !own(values,key)) delete target[key];
        for (const [key,value] of Object.entries(values)) {
          if (own(target,key) && sameJSON(target[key],value)) continue;
          Object.defineProperty(target,key,{value:copy(value),writable:true,enumerable:true,configurable:true});
        }
      }
      function refreshVariables(type) {
        const values=readVariables(type);
        if (type==='global' && !dictionary(settings.variables)) settings.variables={};
        const target=type==='chat'?metadata:settings.variables;
        const key=type==='chat'?'variables':'global';
        if (dictionary(target[key]) && Object.isExtensible(target[key])) showValues(target[key],values);
        else target[key]=values;
      }
      refreshVariables('chat');
      refreshVariables('global');
      const variableView=type=>type==='global'?settings.variables?.global:metadata.variables;
      function saveVariableView(type) {
        const values=copy(variableView(type) || {});
        if (dictionary(values) && !sameJSON(values,readVariables(type))) helper.replaceVariables(values,{type});
      }

      // Keep the public object stable for modules that retain chat_metadata.
      // These host-owned fields have independent storage and must neither be
      // sent with extension state nor be erased by a canonical save receipt.
      const reservedMetadata=new Set(['variables','world_info','lastInContextMessageId','integrity','__proto__','prototype','constructor']);
      const customMetadata=obj=>Object.fromEntries(Object.entries(obj).filter(([k])=>!reservedMetadata.has(k)));
      const readMetadata=()=>copy(customMetadata(metadata));
      let checkpoint={revision:'',data:{}},queuedMetadata=null,metadataWrite=null,metadataEpoch=0;
      function decodeMetadata(raw) {
        if (typeof raw?.revision!=='string' || typeof raw.json!=='string') return null;
        const data=JSON.parse(raw.json);
        return dictionary(data)?{revision:raw.revision,data:customMetadata(data)}:null;
      }
      const showMetadata=data=>showValues(metadata,data,reservedMetadata);
      window.__yjReceiveMetadata=raw=>{
        if (!raw || raw.revision===checkpoint.revision) return;
        const incoming=decodeMetadata(raw);
        if (!incoming) return;
        let draft;
        try {draft=readMetadata();} catch (_) {}
        const stale=!sameJSON(draft,checkpoint.data) && !sameJSON(draft,incoming.data);
        metadataEpoch++;
        metadataWrite=null;
        queuedMetadata=null;
        checkpoint=incoming;
        showMetadata(incoming.data);
        if (stale) report('metadata','host');
      };
      window.__yjReceiveMetadata(config.metadata);
      async function writeMetadata(epoch) {
        if (epoch!==metadataEpoch) return false;
        try {
          while (queuedMetadata) {
            const next=queuedMetadata;
            queuedMetadata=null;
            if (sameJSON(next,checkpoint.data)) continue;
            if (!checkpoint.revision) throw new Error('No metadata snapshot');
            const receipt=await call({type:'saveMetadata',revision:checkpoint.revision,json:JSON.stringify(next)});
            if (epoch!==metadataEpoch) return false;
            const incoming=decodeMetadata(receipt?.metadata);
            if (incoming) checkpoint=incoming;
            if (!incoming || !receipt.saved) throw new Error('Metadata changed');
            if (!queuedMetadata && sameJSON(readMetadata(),next)) showMetadata(incoming.data);
          }
          return true;
        } catch (_) {
          if (epoch===metadataEpoch) {
            queuedMetadata=null;
            showMetadata(checkpoint.data);
            report('metadata','host');
          }
          return false;
        } finally {
          if (epoch===metadataEpoch) metadataWrite=null;
        }
      }
      function queueMetadata(includeChatVariables) {
        if (transcriptSaving) return Promise.resolve(false);
        try {
          if (includeChatVariables) saveVariableView('chat');
          queuedMetadata=readMetadata();
        } catch (_) {
          report('metadata','host');
          return Promise.resolve(false);
        }
        const epoch=metadataEpoch;
        metadataWrite ||= Promise.resolve().then(()=>writeMetadata(epoch));
        return metadataWrite;
      }
      const saveMetadataDebounced=()=>queueMetadata(true);
      async function drainWrites(stageProposal=false) {
        // An extension may edit chat_metadata or the outgoing row in place
        // and rely on ST saving the chat at generation time. Only the proposal
        // gets an implicit save, never an existing message or shared setting.
        if (stageProposal) {
          queueMetadata(false);
          if (pendingRow && messageByKey(messageKey(pendingRow))===pendingRow) {
            try {
              const data=messageData(pendingRow);
              if (!sameJSON(messageBases.get(pendingRow),data)) writeMessage(pendingRow,data);
            } catch (_) { report('messageState','message'); }
          }
        }
        while (queuedChatSave || metadataWrite || pendingMessages.size) {
          const writes=[...pendingMessages.values()].map(write=>write.done);
          if (metadataWrite) writes.push(metadataWrite);
          if (queuedChatSave) writes.push(queuedChatSave.done);
          await Promise.all(writes);
        }
      }
      // Indices are lookup hints only. Pin each edit to a stored turn and side.
      // The local copy remains immediately readable while the native queue commits.
      const pendingMessages = new Map();
      const messageBases=new WeakMap();
      const heardRows=new WeakSet();
      const readOnlyMessage=row=>row?.is_hearing_projection===true || heardRows.has(row);
      let pendingRow=null,pendingEditable=false;
      const pendingUser=row=>!!pendingRow && row===pendingRow;
      const messageScope = o => (typeof o==='string' ? o : o?.type)==='message';
      const messageKey = row => row?.turn_id && !row.is_system && row.sequence!==0
        ? String(row.turn_id) + (row.is_user?':user':':assistant') : null;
      const messageByKey = key => key ? (getContext().chat || []).find(row=>messageKey(row)===key) : undefined;
      function messageAt(opts) {
        const rows=getContext().chat || [];
        const raw=opts?.message_id ?? opts?.id ?? 'latest';
        const token=String(raw).trim().toLowerCase();
        if (token==='latest' || token==='last') return rows[rows.length-1];
        if (!/^-?\d+$/.test(token)) return undefined;
        const id=Number(token);
        return Number.isSafeInteger(id) ? rows[id<0 ? rows.length+id : id] : undefined;
      }
      const messageData = row => !readOnlyMessage(row) && !row?.is_system && dictionary(row?.data) ? copy(row.data) : {};
      // A chat row exposes the active swipe only. The accessor keeps direct
      // SillyTavern writes and TavernHelper's data view on the same object.
      function bindMessage(row) {
        const projected=readOnlyMessage(row);
        if (projected) {
          heardRows.add(row);
          Object.defineProperty(row,'is_hearing_projection',{value:true,enumerable:true,writable:false,configurable:false});
        }
        const swipe=!projected && Number.isSafeInteger(row.swipe_id) && row.swipe_id>=0 ? row.swipe_id : 0;
        const data=messageData(row);
        row.extra=!projected && dictionary(row.extra)?copy(row.extra):{};
        row.swipe_id=swipe;
        row.variables=[];
        row.variables[swipe]=data;
        Object.defineProperty(row,'data',{enumerable:true,configurable:true,
          get(){return this.variables?.[swipe];},
          set(value){
            if (!Array.isArray(this.variables)) this.variables=[];
            this.variables[swipe]=value;
          }});
        messageBases.set(row,copy(data));
        return row;
      }
      function writeMessage(row,values) {
        if (readOnlyMessage(row)) {report('hearing','message');return {};}
        if(readOnlyHistory && !pendingUser(row)) rejectRewindEdit();
        const key=messageKey(row), previous=messageBases.get(row) ?? messageData(row);
        if (!key || !dictionary(values)) return previous;
        const next=copy(values);
        if (!dictionary(next)) return previous;
        if (sameJSON(previous,next)) {
          if (!sameJSON(messageData(row),next)) row.data=copy(next);
          return copy(previous);
        }
        const write={data:next,swipe:row.swipe_id};
        pendingMessages.set(key,write);
        row.data=copy(next);
        messageBases.set(row,copy(next));
        function finish(reply) {
          if (pendingMessages.get(key)!==write) return !!reply?.saved;
          pendingMessages.delete(key);
          refreshHostBindings('isChatSaving');
          const live=messageByKey(key);
          if (!live || readOnlyMessage(live) || live.swipe_id!==write.swipe) return false;
          const accepted=copy(dictionary(reply?.data)?reply.data:previous);
          if (!reply?.saved || sameJSON(live.data,write.data)) live.data=copy(accepted);
          messageBases.set(live,accepted);
          if (!reply?.saved) report('messageState','message');
          return !!reply?.saved;
        }
        write.done=call({type:'replaceMessageVariables',turn_id:String(row.turn_id),is_user:!!row.is_user,
              previous,variables:next}).then(finish,()=>finish(null));
        refreshHostBindings('isChatSaving');
        return copy(next);
      }
      // Save direct ST edits only after native review. Keep object identity:
      // extensions often retain the chat array and their just-pushed row.
      let transcriptSaving=0, transcriptEpoch=0, transcriptBase=[];
      const captureLine=row=>({
        row,id:row.turn_id,user:!!row.is_user,name:row.name,swipe:row.swipe_id ?? 0,
        role:row.role,system:!!row.is_system,hidden:!!row.is_hidden,
        text:row.mes ?? row.message ?? '',extra:copy(row.extra || {}),date:row.send_date
      });
      function captureTranscript() {
        transcriptEpoch++;
        transcriptBase=(getContext().chat || []).map(captureLine);
      }
      function noteDeliveredText(row,text) {
        const before=transcriptBase.find(base=>base.row===row);
        if(before)before.text=text;
      }
      function transcriptText(row,base) {
        // ST exposes mes; helper consumers often edit message instead. A
        // divergent pair is safe only when one side still holds the baseline.
        const a=row.mes,b=row.message;
        if(a===undefined || a===b)return b;
        if(b===undefined)return a;
        if(base && a===base.text)return b;
        if(base && b===base.text)return a;
        throw new Error('Conflicting mes and message edits');
      }
      function transcriptVariables() {
        const before=readVariables('chat'), next=metadata.variables;
        if(!dictionary(next))throw new Error('Expected a chat variable dictionary');
        const changes=[];
        for(const key of new Set([...Object.keys(before),...Object.keys(next)])) {
          if(!own(next,key)){changes.push({key,remove:true});continue;}
          if(own(before,key) && sameJSON(before[key],next[key]))continue;
          const value=next[key], raw=typeof value==='string'?value:JSON.stringify(value);
          if(value==null || typeof raw!=='string' || (typeof value!=='string' && !sameJSON(value,JSON.parse(raw))))
            throw new Error('Use JSON chat variables or explicitly delete the key');
          changes.push({key,value:raw,remove:false});
        }
        if(changes.length && typeof config.acceptChatVariables!=='function')
          throw new Error('Save chat variables separately before editing messages');
        return changes;
      }
      function storedLine(row,base) {
        if(!row || readOnlyMessage(row) || row.is_system || row.is_hidden || row.role==='system')
          throw new Error('Cannot publish a hidden message');
        if(!base && (row.turn_id || row.sequence!=null || (row.swipe_id ?? 0)!==0 ||
           (row.swipes && (!Array.isArray(row.swipes) || row.swipes.length>1))))
          throw new Error('Only independent new lines can be appended');
        const user=!!row.is_user, text=transcriptText(row,base);
        if(row.role!=null && row.role!==(user?'user':'assistant'))
          throw new Error('Conflicting message role');
        const name=row.name ?? (user?getContext().name1:getContext().name2);
        const activeData=row.variables?.[row.swipe_id ?? 0];
        if(row.data!=null && activeData!=null && !sameJSON(row.data,activeData))
          throw new Error('Conflicting message variables');
        const data=row.data ?? activeData ?? {};
        if(typeof text!=='string' || !text.trim() || typeof name!=='string' || !name.trim() ||
           !dictionary(row.extra ?? {}) || !dictionary(data))throw new Error('Expected a named text message');
        const date=typeof row.send_date==='string'?row.send_date:undefined;
        const numericDate=Number.isFinite(row.send_date)?row.send_date:undefined;
        if(row.send_date!=null && date===undefined && numericDate===undefined)
          throw new Error('Unsupported message timestamp');
        return {text,name,user,date,numericDate,extra:JSON.stringify(row.extra ?? {}),data:JSON.stringify(data)};
      }
      function transcriptEdit(rows) {
        if(!Array.isArray(rows))throw new Error('Chat unavailable');
        let changed=null;
        const before=transcriptBase;
        for(let i=0;i<Math.min(rows.length,before.length);i++) {
          const row=rows[i], base=before[i];
          if(!row || base.row!==row || base.id!==row.turn_id || base.user!==!!row.is_user ||
             base.name!==row.name || base.swipe!==(row.swipe_id ?? 0))
            throw new Error('Use the theater to reorder or replace messages');
          if(base.role!==row.role || base.system!==!!row.is_system || base.hidden!==!!row.is_hidden ||
             base.date!==row.send_date)
            throw new Error('Message role, visibility and timestamp are read-only');
          if(row===pendingRow)continue;
          const text=transcriptText(row,base);
          if(text!==base.text || !sameJSON(row.extra ?? {},base.extra)) {
            if(i!==before.length-1 || rows.length!==before.length || readOnlyMessage(row))
              throw new Error('Only the last visible message can be revised with saveChat');
            changed=base;
          }
        }
        if(!changed && rows.length===before.length)return null;
        if(readOnlyHistory)rejectRewindEdit();
        if(config.manual || !checkpoint.revision || !config.session || !hasBoundCharacterSelection() || pendingRow)
          throw new Error('Open the current chat in the active extension panel');
        const patch={metadata:JSON.stringify(readMetadata())};
        const changes=transcriptVariables();
        if(changes.length)patch.variables=changes;
        if(rows.length>before.length) {
          patch.kind='append';
          patch.lines=rows.slice(before.length).map(row=>storedLine(row));
        } else {
          const last=changed ?? before.at(-1);
          if(!last || !messageKey(last.row) || readOnlyMessage(last.row) ||
             (!changed && rows.length!==before.length-1))
            throw new Error('Only an independent final message may be removed');
          Object.assign(patch,{turn:last.id,user:last.user,previous:last.text,swipe:last.swipe,
            kind:changed?'revise':'remove',lines:changed?[storedLine(last.row,last)]:[]});
        }
        for(const {row} of before)if(row!==changed?.row && !sameJSON(messageData(row),messageBases.get(row) || {}))
          throw new Error('Save other message variables separately');
        return JSON.stringify(patch);
      }
      function restoreTranscript(rows) {
        rows.length=0;
        for(const base of transcriptBase) {
          const row=base.row;
          if(!readOnlyMessage(row) && row!==pendingRow) {
            row.mes=row.message=base.text;
            row.extra=copy(base.extra);
            row.data=copy(messageBases.get(row) || {});
            if(Array.isArray(row.swipes) && typeof row.swipes[base.swipe]==='string')
              row.swipes[base.swipe]=base.text;
            if(row.swipe_info?.[base.swipe])row.swipe_info[base.swipe].extra=copy(base.extra);
          }
          rows.push(row);
        }
        showMetadata(checkpoint.data);
        window.__yjSyncChatDOM?.(rows);
      }
      async function commitTranscript(rows,body) {
        if(transcriptSaving || pendingMessages.size || metadataWrite || queuedMetadata)
          throw new Error('Wait for the pending chat write');
        const epoch=transcriptEpoch, revision=checkpoint.revision;
        const edits=JSON.parse(body).variables;
        const proposed=edits?copy(metadata.variables):null;
        const current=()=>epoch===transcriptEpoch && getContext().chat===rows && revision===checkpoint.revision;
        transcriptSaving++;refreshHostBindings('isChatSaving');
        try {
          const receipt=await call({type:'savePluginTranscript',session:config.session,revision,body});
          if(!current())throw new Error('Chat changed during save');
          const incoming=decodeMetadata(receipt?.metadata), next=JSON.parse(receipt?.chatJSON || 'null');
          if(!receipt?.saved || !incoming?.revision || !Array.isArray(next))
            throw new Error('Missing native chat receipt');
          let unchanged=false;
          try {unchanged=body===transcriptEdit(rows);} catch (_) {}
          if(edits) {
            const fields=receipt.variables;
            if(!dictionary(fields) || edits.some(({key,remove,value})=>remove?own(fields,key):fields[key]!==value))
              throw new Error('Missing committed chat variables');
            // Adopt committed values without invoking the write API a second
            // time. Leave a newer local draft for the next explicit save.
            config.acceptChatVariables(storedVariables(fields,'chat'));
            if(sameJSON(proposed,metadata.variables))refreshVariables('chat');
          }
          // A newer local draft may have raced the approval. The actual
          // receipt is authoritative. Never say that the later text was saved.
          checkpoint=incoming;
          showMetadata(incoming.data);
          if(unchanged && rows.length===next.length) {
            for(let i=0;i<rows.length;i++){
              if(readOnlyMessage(rows[i]))continue;
              const row=rows[i];
              Object.assign(row,next[i]);
              bindMessage(row);
              if(Array.isArray(row.swipes))row.swipes[row.swipe_id]=row.mes;
            }
            captureTranscript();
            window.__yjSyncChatDOM?.(rows);
          } else {
            window.__yjReplaceChat(next);
            throw new Error('A later page edit was not part of this saved revision');
          }
          return true;
        } catch (error) {
          if(current()) {
            restoreTranscript(rows);
            if(edits && sameJSON(proposed,metadata.variables))refreshVariables('chat');
          }
          throw error;
        } finally {
          transcriptSaving--;refreshHostBindings('isChatSaving');
        }
      }
      function addOneMessage(row,options={}) {
        const rows=getContext().chat;
        const index=options.forceId ?? rows.indexOf(row);
        if(!Number.isSafeInteger(index) || index<0 || rows[index]!==row ||
           options.insertBefore!=null || options.insertAfter!=null)
          throw new Error('Render a message already present in this chat');
        window.__yjSyncChatDOM?.(rows);
        const node=document.getElementById?.('chat')?.querySelector?.('.mes[mesid="'+index+'"]');
        return node && typeof window.$==='function'?window.$(node):node;
      }
      async function deleteLastMessage() {
        const rows=getContext().chat, last=rows?.at(-1);
        if(readOnlyHistory)rejectRewindEdit();
        if(!last || last===pendingRow || last.sequence===0 || last.is_system ||
           readOnlyMessage(last) || transcriptSaving)throw new Error('Not a removable last message');
        rows.pop();
        window.__yjSyncChatDOM?.(rows);
        if(types.MESSAGE_DELETED)await events.emit(types.MESSAGE_DELETED,rows.length);
      }
      async function createChatMessages(messages,options={}) {
        const rows=getContext().chat;
        if(!Array.isArray(messages) || !messages.length || !Array.isArray(rows) || transcriptSaving ||
           ![undefined,'end',rows.length].includes(options.insert_at))throw new Error('Only append is available');
        if(readOnlyHistory)rejectRewindEdit();
        const next=messages.map(input=>{
          if(!['user','assistant'].includes(input?.role))throw new Error('Expected a user or assistant');
          const user=input.role==='user', text=transcriptText(input);
          if(input.is_user!=null && !!input.is_user!==user)throw new Error('Conflicting message role');
          const row={...input,is_user:user,mes:text,message:text,name:input.name ?? (user?getContext().name1:getContext().name2)};
          storedLine(row);
          return row;
        });
        const epoch=transcriptEpoch, start=rows.length;
        try {
          for(const row of next)rows.push(row);
          window.__yjSyncChatDOM?.(rows);
          if(!await saveChat())throw new Error('Chat save rejected');
        } catch(error) {
          if(transcriptEpoch===epoch && rows[start]===next[0]) {
            rows.splice(start,next.length);
            window.__yjSyncChatDOM?.(rows);
          }
          throw error;
        }
        return getChatMessages(String(start)+'-last');
      }
      async function deleteChatMessages(ids) {
        const selected=Array.isArray(ids)?ids:[ids], rows=getContext().chat;
        if(selected.length!==1 || ![-1,rows.length-1].includes(selected[0]))
          throw new Error('Use the theater to remove earlier messages');
        await deleteLastMessage();
        try {return await saveChat();}
        catch(error) {
          if(rows.length===transcriptBase.length-1)restoreTranscript(rows);
          throw error;
        }
      }
      window.__yjReplaceChat=rows=>{
        if (!Array.isArray(rows)) return;
        const chat=getContext().chat;
        if (!Array.isArray(chat)) return;
        const editable=new Set(rows.filter(row=>!readOnlyMessage(row)).map(messageKey));
        for (const key of pendingMessages.keys()) if (!editable.has(key)) pendingMessages.delete(key);
        refreshHostBindings('isChatSaving');
        const tip=scriptGeneration?.tip;
        const next=rows.map((row,index)=>{
          const write=pendingMessages.get(messageKey(row));
          const value=write && (row.swipe_id ?? 0)===write.swipe ? {...row,data:copy(write.data)} : row;
          // Continuation updates the same visible reply. Extensions often
          // retain the row object (and compare identity) across the await.
          if(tip && index===rows.length-1 && chat.length===rows.length && chat[index]===tip.row &&
             !readOnlyMessage(row) && messageKey(row) && !row.is_user && row.sequence===tip.sequence &&
             tip.row.turn_id===tip.id && (row.swipe_id ?? 0)===tip.swipe && !readOnlyMessage(tip.row)) {
            const live=tip.row;
            Object.assign(live,value);
            tip.id=value.turn_id;
            if(Array.isArray(live.swipes))live.swipes[tip.swipe]=live.mes;
            if(live.swipe_info?.[tip.swipe])live.swipe_info[tip.swipe].extra=copy(live.extra || {});
            return bindMessage(live);
          }
          return bindMessage(value);
        });
        chat.length=0;
        for (const row of next) chat.push(row);
        captureTranscript();
        window.__yjSyncChatDOM?.(chat);
      };
      for (const row of getContext().chat || []) bindMessage(row);
      captureTranscript();
      function lockPending() {pendingEditable=false;}
      function stagePending(incoming,editable) {
        pendingEditable=!!editable;
        if (!incoming?.turn_id || !incoming.is_user || incoming.is_system || !incoming.sequence) {
          pendingRow=null;
          return -1;
        }
        const chat=getContext().chat;
        const existing=messageByKey(messageKey(incoming));
        if (existing && existing===pendingRow && existing.mes===incoming.mes && readOnlyMessage(existing)===readOnlyMessage(incoming)) {
          if (!pendingMessages.has(messageKey(existing)) && !sameJSON(existing.data,incoming.data || {})) {
            existing.data=messageData(incoming);
            messageBases.set(existing,messageData(incoming));
          }
          return chat.indexOf(existing);
        }
        const id=existing?chat.indexOf(existing):chat.length;
        const row=pendingRow=bindMessage({...incoming,id,message_id:id});
        let text=String(row.mes ?? row.message ?? '');
        const set=value=>{
          if (value===text) return;
          if (readOnlyMessage(row)) {report('hearing','message');return;}
          if (!pendingEditable || row!==pendingRow || messageByKey(messageKey(row))!==row ||
              typeof value!=='string' || !value.trim()) {
            report('pendingText','message');
            throw new Error('Pending input is read-only or empty');
          }
          text=value;
          window.__yjSyncChatDOM?.(chat);
          post({type:'setChatMessages',updates:[{turn_id:row.turn_id,is_user:true,message:value}]});
          if (types.MESSAGE_EDITED) void events.emit(types.MESSAGE_EDITED,id);
          if (types.MESSAGE_UPDATED) void events.emit(types.MESSAGE_UPDATED,id);
        };
        for (const key of ['mes','message','action'])
          Object.defineProperty(row,key,{enumerable:true,configurable:true,get:()=>text,set});
        chat[id]=row;
        captureTranscript();
        window.__yjSyncChatDOM?.(chat);
        return id;
      }
      window.__yjApplyMessageEdits=edits=>{
        for (const edit of edits || []) {
          const key=messageKey(edit), row=messageByKey(key);
          if (!row || readOnlyMessage(row) || readOnlyMessage(edit)) continue;
          if (dictionary(edit.data) && !pendingMessages.has(key)) {
            row.data=copy(edit.data);
            messageBases.set(row,copy(edit.data));
          }
          if (typeof edit.message==='string') {
            row.message=row.mes=edit.message;
            noteDeliveredText(row,edit.message);
            if (row.is_user) for (const sibling of getContext().chat) {
              if (sibling.turn_id===row.turn_id && !readOnlyMessage(sibling)) sibling.action=edit.message;
            }
          }
        }
        window.__yjSyncChatDOM?.(getContext().chat);
      };
      let queuedChatSave=null;
      function saveChatDebounced() {
        if(queuedChatSave)return queuedChatSave.done;
        const ticket={};
        queuedChatSave=ticket;
        ticket.done=Promise.resolve().then(async()=>{
          if(queuedChatSave!==ticket)return false;
          queuedChatSave=null;
          refreshHostBindings('isChatSaving');
          try { return await saveChat(); }
          catch (_) {report('state','chat');return false;}
        });
        refreshHostBindings('isChatSaving');
        return ticket.done;
      }
      function cancelDebouncedChatSave() {
        const wasWaiting=queuedChatSave!==null;
        queuedChatSave=null;
        refreshHostBindings('isChatSaving');
        return wasWaiting;
      }
      async function saveChat() {
        const rows=getContext().chat;
        if(transcriptSaving)throw new Error('Chat save already in progress');
        const body=transcriptEdit(rows);
        if(body)return commitTranscript(rows,body);
        const writes=[];
        for (const row of getContext().chat || []) {
          const key=messageKey(row);
          if (!key || !messageBases.has(row)) continue;
          if (readOnlyMessage(row)) {
            if (!sameJSON(row.data,{})) {
              row.data={};
              report('hearing','message');
              writes.push(false);
            }
            continue;
          }
          const current=messageData(row);
          if (!sameJSON(messageBases.get(row),current)) writeMessage(row,current);
          const queued=pendingMessages.get(key);
          if (queued) writes.push(queued.done);
        }
        writes.push(saveMetadataDebounced());
        // Prompt edits and extension preferences have their own explicit
        // save operations. A chat flush must never push either draft.
        return (await Promise.all(writes)).every(Boolean);
      }
      const scriptFor = (owner,opts) => {
        const id = opts?.script_id ?? opts?.scriptId ?? owner?.helper?.id ?? owner?.id;
        if (!id) return undefined;
        const exact = registry.get(contextKey(opts?.scope || owner?.scope,id));
        if (exact || opts?.scope) return exact;
        const candidates=trees.filter(t=>t.id===id);
        return candidates.length===1 ? candidates[0] : undefined;
      };
      function variableAPI(owner) {
        const rowFor = opts => {
          const type = typeof opts === 'string' ? opts : opts?.type;
          if (type === 'script') return scriptFor(owner,opts) || null;
          if (type === 'preset') return presetData;
          if (type && !['message','chat','global'].includes(type)) return null;
          return undefined;
        };
        function getVariables(opts) {
          if (messageScope(opts)) return messageData(messageAt(opts));
          const row = rowFor(opts);
          if (row !== undefined) return copy(row?.data || {});
          const type=typeof opts==='string'?opts:opts?.type;
          return copy(variableView(type) || {});
        }
        function replaceVariables(vars,opts) {
          if (messageScope(opts)) return writeMessage(messageAt(opts),vars);
          const row = rowFor(opts);
          if (row === undefined) {
            const type=typeof opts==='string'?opts:opts?.type;
            if(type!=='global' && transcriptSaving)throw new Error('Wait for the pending chat review');
            const result = original.replaceVariables(copy(vars),opts);
            refreshVariables(type==='global'?'global':'chat');
            return copy(result);
          }
          // Disabled tasks expose a placeholder, not their saved data. Never
          // persist a value derived from that placeholder over a real snapshot.
          if (!row || row.enabled === false || !vars || typeof vars !== 'object') return getVariables(opts);
          row.data = copy(vars);
          post({type:'scriptVariables', id:row.id, scope:row.scope, variables:row.data});
          return copy(row.data);
        }
        function updateVariablesWith(fn,opts) {
          const vars = getVariables(opts);
          if (typeof fn !== 'function') return vars;
          const message=messageScope(opts);
          if (message && readOnlyMessage(messageAt(opts))) {report('hearing','message');return vars;}
          const key=message ? messageKey(messageAt(opts)) : null;
          const snapshot=message ? JSON.stringify(vars) : '';
          const res = fn(vars);
          const finish = v => {
            const values=v && typeof v==='object'?v:vars;
            if (!message) return replaceVariables(values,opts);
            const live=messageByKey(key);
            if (!live || readOnlyMessage(live)) return {};
            if (JSON.stringify(messageData(live))!==snapshot) throw new Error('Message variables changed');
            return writeMessage(live,values);
          };
          return res && typeof res.then === 'function' ? res.then(finish) : finish(res);
        }
        const insertOrAssignVariables = (v,o) => updateVariablesWith(d=>merge(d,v),o);
        const insertVariables = (v,o) => updateVariablesWith(d=>merge(copy(v),d),o);
        function variablePath(vars,key) {
          key=String(key ?? '');
          const parts=own(vars,key)?[key]:key.split('.');
          if (parts.some(k=>!k || k==='__proto__' || k==='constructor' || k==='prototype')) throw new Error('Invalid variable path');
          return parts;
        }
        function getVariable(key,opts) {
          const vars=getVariables(opts);
          return variablePath(vars,key).reduce((row,part)=>own(row,part)?row[part]:undefined,vars);
        }
        function setVariable(key,value,opts) {
          const vars=copy(getVariables(opts));
          const path=variablePath(vars,key),tail=path.pop();
          let row=vars;
          for (const part of path) {
            if (!own(row,part) || !row[part] || typeof row[part]!=='object') row[part]={};
            row=row[part];
          }
          row[tail]=copy(value);
          replaceVariables(vars,opts);
          return getVariable(key,opts);
        }
        function deleteVariable(key,opts) {
          const vars = copy(getVariables(opts));
          const path=variablePath(vars,key),tail=path.pop();
          const row=path.reduce((obj,part)=>own(obj,part)?obj[part]:undefined,vars);
          const deleted = own(row,tail);
          if (deleted) delete row[tail];
          return {variables:deleted ? replaceVariables(vars,opts) : vars, delete_occurred:deleted};
        }
        const getScriptId = () => String(owner?.helper?.id || owner?.id || '');
        const getScriptName = () => String(owner?.helper?.name || owner?.name || '');
        const getScriptTrees = opts => {
          const type = typeof opts === 'string' ? opts : opts?.type;
          return copy(trees.filter(t=>!type || type === 'all' || type === t.scope || (type === 'character' && t.scope === 'card')));
        };
        const replaceScriptTrees=(rows,opts)=>{
          const before=getScriptTrees(opts);
          const descriptor=row=>{const {data,...meta}=row;return JSON.stringify(meta);};
          if (!Array.isArray(rows) || rows.length!==before.length || rows.some((row,i)=>
              !row || descriptor(row)!==descriptor(before[i]) || !row.data || Array.isArray(row.data) || typeof row.data!=='object' ||
              (before[i].enabled===false && !sameJSON(row.data,before[i].data)))) {
            throw new Error('Only data changes on enabled scripts are allowed');
          }
          rows.forEach((row,i)=>{
            if (!sameJSON(row.data,before[i].data))
              replaceVariables(row.data,{type:'script',scope:row.scope,script_id:row.id});
          });
          return getScriptTrees(opts);
        };
        return {getScriptId,getScriptName,getScriptTrees,replaceScriptTrees,getVariables,replaceVariables,updateVariablesWith,
                insertVariables,insertOrAssignVariables,getVariable,setVariable,deleteVariable};
      }
      const unscoped = variableAPI(null);
      unscoped.getGlobalVar=key=>unscoped.getVariable(key,'global');
      unscoped.setGlobalVar=(key,value)=>value==null?unscoped.deleteVariable(key,'global'):unscoped.setVariable(key,value,'global');
      Object.assign(helper,unscoped);
      Object.assign(window,unscoped);
      function variableScope(type) {
        const get=key=>unscoped.getVariable(key,{type});
        const set=(key,value)=>unscoped.setVariable(key,value,{type});
        const add=(key,value)=>{
          const before=get(key) ?? 0;
          return set(key,Number.isFinite(Number(value)) && Number.isFinite(Number(before))?
            Number(before)+Number(value):String(before)+String(value));
        };
        return {get,set,add,has:key=>get(key)!==undefined,increment:key=>add(key,1),decrement:key=>add(key,-1),
          delete:key=>unscoped.deleteVariable(key,{type}).delete_occurred};
      }
      const variables={local:variableScope('chat'),global:variableScope('global')};
      const eventOn = (name,fn) => {
        const stop = events.on(name,fn);
        const off = typeof stop === 'function' ? stop : ()=>events.off(name,fn);
        off.stop = off;
        return off;
      };
      const eventOnce = (name,fn) => {
        const stop = events.once(name,fn);
        const off = typeof stop === 'function' ? stop : ()=>events.off(name,fn);
        off.stop = off;
        return off;
      };
      events.makeLast = (name,fn)=>{events.off(name,fn);return events.on(name,fn);};
      const eventAPI = {
        eventOn,eventOnce, eventEmit:(...args)=>events.emit(...args),
        eventRemoveListener:(name,fn)=>events.off(name,fn),
        eventMakeFirst:(name,fn)=>{events.off(name,fn);return events.makeFirst(name,fn);},
        eventMakeLast:events.makeLast, eventClearEvent:name=>events.off(name),
        getButtonEvent:name=>'xb_script_btn_' + String(name || '')
      };
      // Manual host emit() delegates to its original helper, so retain that method.
      if (!window.__stEventSource) delete eventAPI.eventEmit;
      Object.assign(helper,eventAPI);
      Object.assign(window,eventAPI,{tavern_events:types,iframe_events:types,eventSource:events,event_types:types});
      const refs = tasks.map(task=>({task,scope:task.scope || 'preset'}));
      // Caller-supplied generation IDs are lookup aliases only. Native model
      // approvals always use the actual owner ID and scope on the task.
      const taskOutputs=new Map();
      const taskKey=owner=>contextKey(owner.scope || 'preset',owner.id);
      const outputAlias=key=>String(key ?? '').trim().replace(/^task:/i,'');
      let outputChat=String(config.session || '');
      function resetTaskOutputs(chat) {
        if (chat!=null && String(chat)===outputChat) return;
        outputChat=String(chat ?? '');
        taskOutputs.clear();
      }
      window.addEventListener?.('pagehide',()=>resetTaskOutputs(null),{once:true});
      function outputFor(key,owner) {
        const alias=outputAlias(key);
        const mine=owner?.id?taskOutputs.get(taskKey(owner)):null;
        if (mine && (!alias || mine.names.has(alias))) return mine;
        if (!alias) return null;
        const found=Array.from(taskOutputs.values()).filter(item=>item.names.has(alias));
        return found.length===1 ? found[0] : null;
      }
      const statusAPI=owner=>({
        getStatus(key) {
          const row=outputFor(key,owner);
          return row?{isStreaming:row.streaming,text:row.text,status:row.status}:null;
        },
        getLastGeneration(key) {
          const row=outputFor(key,owner);
          return row?.status==='completed'?row.text:'';
        }
      });
      const sharedStatus=statusAPI(null);
      async function taskGeneration(payload,owner,alias,active,signal) {
        if (!owner?.id || (payload.type==='generateRaw' && !owner.commands)) return call(payload);
        const key=taskKey(owner);
        const row={names:new Set([owner.id,owner.name,alias].map(outputAlias).filter(Boolean)),
          streaming:false,text:'',status:'pending'};
        taskOutputs.set(key,row);
        const live=()=>taskOutputs.get(key)===row && (!active || active());
        try {
          const value=await call(payload,(text,streaming)=>{
            if (!live() || typeof text!=='string' || row.status==='completed' || row.status==='failed') return;
            row.streaming=streaming===true;
            row.status='running';
            row.text=text;
          },signal);
          if (!live()) throw new DOMException('Aborted','AbortError');
          // Native templates return a variable dictionary or UI summary. Their
          // actual model response arrives through the progress callback.
          if (payload.type==='generateRaw' && typeof value==='string') row.text=value;
          row.status=row.text?'completed':'empty';
          row.streaming=false;
          return value;
        } catch (error) {
          row.status='failed';
          row.streaming=false;
          row.text='';
          throw error;
        }
      }
      function find(name,scope) {
        const key = String(name || '').replace(/^task:/i,'');
        const pool = refs.filter(r=>!scope || r.scope === scope);
        return pool.find(r=>r.task.id === key) || pool.find(r=>r.task.name === key) || null;
      }
      async function setProps(name,props,scope) {
        if(readOnlyHistory)rejectRewindEdit();
        const ref = find(name,scope);
        if (!ref || ref.task.disabled || !props || typeof props !== 'object') return false;
        const target = ref.task;
        const edits = copy(props);
        for (const row of [edits,edits.x?.LittleWhiteBox,edits.LittleWhiteBox]) {
          if (!row || typeof row!=='object') continue;
          for (const k of ['id','name','commands','browserSource','scope','helper','assignedProfileID',
                           'automaticModelCallsAllowed','requiresModelBinding','hasModel','autoRuns']) delete row[k];
          if (!target.autoEnabled && row.autoEnabled) return false;
        }
        merge(target,edits);
        const box = edits.x?.LittleWhiteBox || edits.LittleWhiteBox || edits;
        target.x ||= {};
        target.x.LittleWhiteBox = merge(target.x.LittleWhiteBox || {},box);
        target.LittleWhiteBox = target.x.LittleWhiteBox;
        if (box !== edits) merge(target,box);
        post({type:'setProps',name:target.id,scope:ref.scope,props:edits});
        return true;
      }
      function sourceOf(t) {
        return String(t.commands || '').replace(/^[\s\S]*?<<taskjs>>/i,'').replace(/<<\/taskjs>>\s*$/i,'').trim();
      }
      async function runTask(name,scope,manual=true) {
        const ref = find(name,scope);
        if (!ref || ref.task.disabled || (config.automatic===false && !config.manual)) throw new Error('Task unavailable');
        const t = ref.task, key = contextKey(ref.scope,t.id);
        if (activeTasks.has(key)) throw new Error('Task already running');
        if (t.requiresModelBinding && (!t.hasModel || (!manual && !t.automaticModelCallsAllowed))) {
          report('binding',t.id); throw new Error('Task requires an approved local profile');
        }
        activeTasks.add(key);
        try {
          if (!/<<taskjs>>/i.test(t.commands || '')) {
            return await taskGeneration({type:'runTask',name:t.id,scope:ref.scope},{...t,scope:ref.scope});
          }
          return await execute({...t,manual},t.browserSource || sourceOf(t));
        } finally { activeTasks.delete(key); }
      }
      window.XBTasks = {list:scope=>refs.filter(r=>!scope || r.scope===scope), find,setProps,run:runTask,
                        runTask, get:name=>find(name)?.task};
      // This is a timestamp map shared by a panel and its task. Assigning a flag
      // must never start a second request before the panel calls /xbqte.
      window.__xbManualRunTasks = Object.create(null);

      function splitPipeline(raw) {
        let token='', quote='', depth=0, escaped=false;
        const out=[];
        for (const c of String(raw)) {
          if (escaped) {token+=c;escaped=false;continue;}
          if (c==='\\') {escaped=true;token+=c;continue;}
          if (quote) {token+=c;if(c===quote)quote='';continue;}
          if (c==='"'||c==="'"||c.charCodeAt(0)===96) quote=c;
          if (c==='{'||c==='[') depth++;
          if (c==='}'||c===']') depth=Math.max(0,depth-1);
          if (c==='|'&&!depth) {out.push(token.trim());token='';continue;}
          token+=c;
        }
        if (token.trim()) out.push(token.trim());
        return out;
      }
      function unquote(v) {
        const s=String(v ?? '').trim();
        if (/^"(?:\\.|[^"\\])*"$/.test(s)) {try{return JSON.parse(s);}catch(_){}}
        return s.replace(/^(['"])([\s\S]*)\1$/,'$2').replace(/\\\|/g,'|');
      }
      function decodeTop64(b64) {
        let norm = b64.replace(/-/g,'+').replace(/_/g,'/');
        norm += '='.repeat((4-norm.length%4)%4);
        const text = new TextDecoder().decode(Uint8Array.from(atob(norm),c=>c.charCodeAt(0)));
        try {
          const input=JSON.parse(text);
          const rows=Array.isArray(input) ? input : input.messages || input.ordered_prompts;
          if (Array.isArray(rows)) return rows.map(r=>({role:r.role || 'user',content:String(r.content ?? r.text ?? '')}));
        } catch (_) {}
        const pattern=/(sys|system|user|assistant)\s*=\s*\{([\s\S]*?)\}(?=\s*;\s*(?:sys|system|user|assistant)\s*=|\s*;?\s*$)/gi;
        const rows=Array.from(text.matchAll(pattern),m=>({role:m[1].toLowerCase()==='sys'?'system':m[1].toLowerCase(),content:m[2]}));
        return rows.length ? rows : [{role:'user',content:text}];
      }
      // Third-party command definitions stay on this page. Their callbacks
      // are never serialized, installed as native commands or sent to a model.
      const ARGUMENT_TYPE={STRING:'string',NUMBER:'number',RANGE:'range',BOOLEAN:'bool',VARIABLE_NAME:'varname',
        CLOSURE:'closure',SUBCOMMAND:'subcommand',LIST:'list',DICTIONARY:'dictionary'};
      const enumTypes={enum:'enum',command:'command',namedArgument:'namedArgument',variable:'variable',
        qr:'qr',macro:'macro',number:'number',name:'name',
        getBasedOnIndex(i=0){return Object.keys(this).filter(k=>typeof this[k]==='string')[i%8];}};
      const enumIcons={default:'◊',variable:'𝑥',localVariable:'L',globalVariable:'G',scopeVariable:'S',character:'👤',
        group:'👥',persona:'🧙',qr:'QR',closure:'𝑓',macro:'{{',tag:'🏷',world:'🌐',preset:'⚙',file:'📄',message:'💬',
        true:'✔',false:'✘',boolean:'🔲',string:'📝',number:'1',array:'[]',enum:'📚',dictionary:'{}',
        user:'👤',assistant:'🤖',system:'⚙',getRoleIcon(role){return this[role] || this.default;},
        getDataTypeIcon(value){return this[Array.isArray(value)?'array':typeof value] || this.default;}};
      const asList=x=>x==null?[]:Array.isArray(x)?x:[x];
      class SlashCommandEnumValue {
        constructor(value,description=null,type='enum',typeIcon='◊',matchProvider=null,valueProvider=null,makeSelectable=false) {
          Object.assign(this,{value,description,type:type??'enum',typeIcon,matchProvider,valueProvider,makeSelectable});
        }
        toString(){return String(this.value);}
      }
      class SlashCommandArgument {
        constructor(description,types,isRequired=false,acceptsMultiple=false,defaultValue=null,enums=[],enumProvider=null,forceEnum=false) {
          const enumList=asList(enums).map(v=>typeof v==='string'?new SlashCommandEnumValue(v):v);
          Object.assign(this,{description,typeList:asList(types),isRequired,acceptsMultiple,defaultValue,enumList,enumProvider,forceEnum});
        }
        static fromProps(p={}) {
          return new this(p.description,p.typeList??[ARGUMENT_TYPE.STRING],p.isRequired,p.acceptsMultiple,p.defaultValue,
            p.enumList,p.enumProvider,p.forceEnum);
        }
      }
      class SlashCommandNamedArgument extends SlashCommandArgument {
        constructor(name,description,types,required,multiple,defaultValue,enums,aliases,provider,force) {
          super(description,types,required,multiple,defaultValue,enums,provider,force);
          this.name=name;
          this.aliasList=asList(aliases);
        }
        static fromProps(p={}) {
          return new this(p.name,p.description,p.typeList??[ARGUMENT_TYPE.STRING],p.isRequired,p.acceptsMultiple,p.defaultValue,
            p.enumList,p.aliasList??p.aliases,p.enumProvider,p.forceEnum);
        }
      }
      class SlashCommand {
        constructor(){
          Object.assign(this,{aliases:[],splitUnnamedArgument:false,namedArgumentList:[],unnamedArgumentList:[],
            isExtension:false,isThirdParty:false});
        }
        static fromProps(input){return Object.assign(new this(),input);}
      }
      class SlashCommandScopeVariableExistsError extends Error {}
      class SlashCommandScopeVariableNotFoundError extends Error {}
      class SlashCommandScope {
        constructor(parent=null) {
          this.parent=parent;
          this.variables=Object.create(null);
          this.macros=Object.create(null);
        }
        get variableNames(){return Object.keys(this.variables);}
        get allVariableNames(){return Array.from(new Set([...this.variableNames,...(this.parent?.allVariableNames || [])]));}
        get macroList(){return [...Object.keys(this.macros).map(key=>({key,value:this.macros[key]})),...(this.parent?.macroList || [])];}
        get pipe(){return this.localPipe??this.parent?.pipe;}
        set pipe(value){this.localPipe=value;}
        getCopy(){
          const out=new SlashCommandScope(this.parent);
          Object.assign(out.variables,this.variables);
          Object.assign(out.macros,this.macros);
          out.localPipe=this.localPipe;
          return out;
        }
        setMacro(key,value,overwrite=true){
          if(overwrite || !this.macroList.some(row=>row.key===key))this.macros[key]=value;
        }
        existsVariableInScope(key){return own(this.variables,key);}
        existsVariable(key){return this.existsVariableInScope(key) || !!this.parent?.existsVariable(key);}
        letVariable(key,value){
          if(this.existsVariableInScope(key))throw new SlashCommandScopeVariableExistsError('Duplicate variable');
          this.variables[key]=value;
        }
        owner(key){
          if(this.existsVariableInScope(key))return this;
          if(this.parent)return this.parent.owner(key);
          throw new SlashCommandScopeVariableNotFoundError('Unknown variable');
        }
        setVariable(key,value,index=null,type=null){
          const vars=this.owner(key).variables;
          if(index==null)vars[key]=value;
          else {
            const container=typeof vars[key]==='string'?JSON.parse(vars[key]):vars[key];
            let target=value;
            if(type==='number')target=Number(value);
            else if(type==='bool' || type==='boolean')target=/^(true|1|on|yes)$/i.test(value);
            else if(type==='string')target=String(value);
            else if(type==='json')target=JSON.parse(value);
            Object.defineProperty(container,index,{value:target,enumerable:true,configurable:true,writable:true});
            vars[key]=JSON.stringify(container);
          }
          return value;
        }
        getVariable(key,index=null){
          const value=this.owner(key).variables[key];
          if(index==null)return typeof value==='string' && value.trim()!=='' && !isNaN(Number(value))?Number(value):value??'';
          let obj=value;
          try{obj=JSON.parse(value);}catch(_){}
          const result=own(obj,index)?obj[index]:'';
          return typeof result==='object'?stringify(result):result??'';
        }
      }
      class SlashCommandAbortSignal {
        constructor(){this.aborted=false;this.paused=false;this.isQuiet=false;}
      }
      class SlashCommandAbortController {
        constructor(){this.signal=new SlashCommandAbortSignal();this.handlers=new Map();}
        addEventListener(event,fn,options) {
          if(typeof fn!=='function')return;
          if(!this.handlers.has(event))this.handlers.set(event,new Map());
          this.handlers.get(event).set(fn,!!options?.once);
        }
        removeEventListener(event,fn){this.handlers.get(event)?.delete(fn);}
        emit(event,reason){
          this.signal.reason=reason;
          for(const [fn,once] of this.handlers.get(event) || []) {
            if(once)this.removeEventListener(event,fn);
            fn({type:event,target:this});
          }
        }
        abort(reason='Aborted',isQuiet=false){this.signal.aborted=true;this.signal.isQuiet=isQuiet;this.emit('abort',reason);}
        pause(reason='Paused'){this.signal.paused=true;this.emit('pause',reason);}
        continue(reason='Resumed'){this.signal.paused=false;this.emit('continue',reason);}
      }
      class SlashCommandClosureResult {
        constructor(pipe='') {this.pipe=pipe;this.isError=false;this.isAborted=false;this.isBreak=false;}
      }
      class SlashCommandClosure {
        constructor(parent=null) {
          this.scope=new SlashCommandScope(parent);
          this.rawText='';this.executeNow=false;
        }
        toString(){return this.executeNow?'[Closure]()':'[Closure]';}
        get commandCount(){return splitPipeline(this.rawText).filter(Boolean).length;}
        getCopy(){
          const next=Object.assign(new SlashCommandClosure(),this);
          next.scope=this.scope.getCopy();
          return next;
        }
        execute() {
          return slashResult(this.rawText,this.owner,{scope:this.scope,abortController:this.abortController,
            debugController:this.debugController,parserFlags:this.parserFlags});
        }
      }
      const commonEnumProviders={
        boolean(mode='trueFalse'){
          const choices=mode==='onOffToggle'?['on','off','toggle']:mode==='onOff'?['on','off']:['true','false'];
          return ()=>choices.map(v=>new SlashCommandEnumValue(v,null,'macro',enumIcons.boolean));
        },
        variables(...kinds){
          return (_,scope)=>{
            const names=new Set();
            if(!kinds.length || kinds.includes('scope'))for(const name of scope?.allVariableNames || [])names.add(name);
            for(const [type,group] of [['chat','local'],['global','global']]) {
              if(kinds.length && !kinds.includes(type) && !kinds.includes(group))continue;
              for(const name of Object.keys(helper.getVariables({type}) || {}))names.add(name);
            }
            return Array.from(names,n=>new SlashCommandEnumValue(n,null,'variable',enumIcons.variable));
          };
        },
        worlds:()=>catalog.names.map(n=>new SlashCommandEnumValue(n,null,'name',enumIcons.world)),
        messageNames:()=>Array.from(new Set((getContext().chat || []).map(m=>m.name).filter(Boolean)),n=>new SlashCommandEnumValue(n)),
        messageRoles:()=>['system','user','assistant'].map(n=>new SlashCommandEnumValue(n,null,'name',enumIcons[n])),
        messages:({allowIdAfter=false}={})=>()=>{
          const chat=getContext().chat || [];
          return Array.from({length:chat.length+Number(allowIdAfter)},(_,i)=>new SlashCommandEnumValue(String(i),chat[i]?.name,'number'));
        },
        injects:()=>Object.keys(extensionPrompts).map(n=>new SlashCommandEnumValue(n)),
        types:()=>Object.values(ARGUMENT_TYPE).map(n=>new SlashCommandEnumValue(n))
      };
      function commandToken(raw){
        let quote='',escape=false,level=0,i=0;
        for(;i<raw.length;i++) {
          const c=raw[i];
          if(escape){escape=false;continue;}
          if(c==='\\'){escape=true;continue;}
          if(quote){if(c===quote)quote='';continue;}
          if(c==='"'||c==="'"||c.charCodeAt(0)===96){quote=c;continue;}
          if(c==='{'||c==='[')level++;
          else if(c==='}'||c===']')level=Math.max(0,level-1);
          if(!level && /\s/.test(c))break;
        }
        return [raw.slice(0,i),raw.slice(i).trimStart()];
      }
      function commandMacros(raw,scope) {
        return String(raw).replace(/\{\{([^{}]+)\}\}/g,(token,key)=>{
          const [verb,...parts]=key.trim().split('::'),name=parts[0] || '';
          switch(verb.toLowerCase()) {
            case 'pipe':return stringify(scope.pipe);
            case 'user':return getContext().name1??'';
            case 'char':return currentCharacterName();
            case 'var':return scope.existsVariable(name)?stringify(scope.getVariable(name,parts[1])):'';
            case 'getvar':case 'getglobalvar':{
              const vars=helper.getVariables({type:verb.toLowerCase()==='getvar'?'chat':'global'});
              return own(vars,name)?stringify(vars[name]):'';
            }
          }
          const rule=scope.macroList.find(x=>x.key===key.trim()) || scope.macroList.find(x=>{
            const pattern=x.key.split('::');
            return pattern.shift()===verb && pattern.length===parts.length && pattern.every((v,i)=>v==='*'||v===parts[i]);
          });
          if(rule)return stringify(rule.value);
          if(verb.toLowerCase()==='arg')return '';
          return MacroRegistry.hasMacro(verb)?evaluateMacros(token):token;
        });
      }
      async function customSlash(command,key,raw,scope,controller,owner,options,hasPipe){
        const record=commandRecord(command);
        if(!record || (options.confirmed && record!==options.confirmed))throw new Error('Command changed');
        const flags=options.parserFlags??{};
        const args=Object.create(null),defs=asList(command.namedArgumentList);
        async function argument(token) {
          const closure=token.match(/^\{:([\s\S]*):\}(\(\))?$/);
          if(!closure)return commandMacros(unquote(token),scope);
          if(options.confirmed)throw new Error('Inline closures need a script context');
          const block=new SlashCommandClosure(scope);
          block.rawText=closure[1].trim();block.owner=owner;
          block.abortController=controller;block.parserFlags=flags;
          block.executeNow=!!closure[2];
          if(!block.executeNow)return block;
          const result=await block.execute();
          if(result.isError || result.isAborted)throw new Error('Closure failed');
          return result.pipe;
        }
        let rest=raw;
        while(rest){
          const assignment=rest.match(/^([\w-]+)=/);
          if(!assignment)break;
          const [token,tail]=commandToken(rest.slice(assignment[0].length));
          rest=tail;
          const name=assignment[1],definition=defs.find(d=>d?.name===name);
          const item=await argument(token);
          if(definition?.acceptsMultiple)(args[name]??=[]).push(item);
          else args[name]=item;
        }
        const provided=rest.length>0;
        let value;
        if(command.splitUnnamedArgument && asList(command.unnamedArgumentList).length && provided) {
          value=[];
          const count=Number(command.splitUnnamedArgumentCount);
          while(rest) {
            const [part,tail]=count>0 && value.length+1===count?[rest,'']:commandToken(rest);
            value.push(await argument(part));
            rest=tail;
          }
        } else {
          value=provided?await argument(rest):hasPipe?scope.pipe??'':'';
          if(command.splitUnnamedArgument && !Array.isArray(value))value=[value];
        }
        Object.assign(args,{_scope:scope,_parserFlags:flags,_abortController:controller,
                           _debugController:options.debugController,_hasUnnamedArgument:provided || hasPipe});
        if(controller?.signal?.aborted || commands[key]!==command || commandRecord(command)!==record)
          throw new Error('Command changed');
        return stringify(await command.callback(args,value));
      }
      // Shared reply sets are projected by the native host. Missing slots
      // cannot be reindexed. No hidden action is run during page creation.
      const quickSets=new Map(),quickByIndex=new Map(),quickByName=new Map();
      const quickRows=new Map(),quickRunning=new Set();
      function quickByLabel(setName,label){
        const set=quickSets.get(setName);
        return set?.qrList.find(q=>Number.isInteger(label)?q.id===label:q.label===label);
      }
      function findQuickReply(name) {
        if(quickByName.has(name))return quickByName.get(name);
        const dot=name.indexOf('.');
        return dot<1?undefined:quickByLabel(name.slice(0,dot),name.slice(dot+1));
      }
      function visibleQuickSets(scope='all') {
        if(!['all','global','chat','character'].includes(scope))throw new Error('Unknown scope');
        return Array.from(quickSets.values()).filter(set=>scope==='all'||set.scopes.includes(scope));
      }
      async function executeQuick(q,args,byIndex,options,owner){
        const row=quickRows.get(q);
        if(!row)throw new Error('Quick reply unavailable');
        if(quickRunning.has(q))throw new Error('Recursive quick reply');
        if(owner?.frameActive && !owner.frameActive())throw new Error('Inactive script');
        const scope=new SlashCommandScope();
        for(const [key,value] of Object.entries(args||{})) {
          if(!key.startsWith('_')&&key!=='isAutoExecute')scope.setMacro('arg::'+key,stringify(value));
        }
        const input=document.getElementById?.('send_textarea')?.value || '';
        scope.setMacro('input',input);
        const active={...options,scope};
        if(active.abortController?.signal?.aborted)throw new Error('Command aborted');
        quickRunning.add(q);
        try {
          if(!row.disableSend && row.message.trimStart().startsWith('/')) {
            // Split the original source first. Substituted arguments never
            // become new slash commands, even when they contain a pipe.
            return await slash(row.message,owner,active);
          }
          let value=commandMacros(row.message,scope);
          if(byIndex && row.injectInput && input && !row.message.includes('{{input}}'))
            value=row.placeBeforeInput?value+' '+input:input+' '+value;
          post({type:'composeInput',value});
          return value;
        } finally {quickRunning.delete(q);}
      }
      for(const row of asList(config.quickReplies)){
        if(!row || typeof row.set!=='string' || typeof row.label!=='string' || typeof row.message!=='string' ||
          !Array.isArray(row.scopes) || !row.scopes.length)continue;
        if(!quickSets.has(row.set))quickSets.set(row.set,{name:row.set,qrList:[],scopes:[...row.scopes],
          disableSend:!!row.disableSend,injectInput:!!row.injectInput,placeBeforeInput:!!row.placeBeforeInput});
        const set=quickSets.get(row.set);
        const qr={id:row.id,label:row.label,message:row.message,isHidden:!!row.isHidden,
          execute:(args={},_editor=false,isRun=false,options={})=>executeQuick(qr,args,!isRun,options,null),
          onExecute:()=>executeQuick(qr,{},true,{},null)};
        set.qrList.push(qr);
        quickRows.set(qr,{...row,set});
        if(row.preferred && !quickByName.has(row.label))quickByName.set(row.label,qr);
        if(Number.isInteger(row.index)&&row.index>=0)quickByIndex.set(row.index,qr);
      }
      const quickReplyApi={
        getSetByQr:qr=>quickRows.get(qr)?.set,
        getSetByName:name=>quickSets.get(name),
        getQrByLabel:quickByLabel,
        executeQuickReplyByIndex:index=>executeQuick(quickByIndex.get(index),{},true,{},null),
        executeQuickReply:(set,label,args={},options={})=>executeQuick(quickByLabel(set,label),args,true,options,null)
      };
      const executeQuickReplyByName=(name,args={},options={})=>executeQuick(findQuickReply(String(name)),args,false,options,null);
      window.quickReplyApi=quickReplyApi;
      window.executeQuickReplyByName=executeQuickReplyByName;
      async function slash(script, owner, options={}) {
        options=options || {};
        const scope=options.scope || new SlashCommandScope();
        const controller=options.abortController || new SlashCommandAbortController();
        let pipe=scope.pipe??'',started=false;
        for (const segment of splitPipeline(script)) {
          if(controller.signal?.aborted)throw new Error('Command aborted');
          if(controller.signal?.paused && controller.addEventListener) {
            await new Promise(resolve=>{
              const finish=()=>{controller.removeEventListener?.('continue',finish);controller.removeEventListener?.('abort',finish);resolve();};
              controller.addEventListener('continue',finish);
              controller.addEventListener('abort',finish);
            });
            if(controller.signal?.aborted)throw new Error('Command aborted');
          }
          const match = segment.match(/^\/([^\s]+)\s*([\s\S]*)$/);
          if (!match) continue;
          const key=match[1].toLowerCase(),registered=commands[key],hasPipe=started;
          started=true;
          scope.pipe=pipe;
          if(registered || options.confirmed) {
            pipe=await customSlash(registered,key,match[2],scope,controller,owner,options,hasPipe);
            if(controller.signal?.aborted)throw new Error('Command aborted');
            continue;
          }
          const verb=key.replace(/^xb(?=(get|set)var$)/,''),opts=Object.create(null);
          const expand=v=>commandMacros(v,scope);
          let value=match[2];
          while (true) {
            const arg=value.match(/^([\w-]+)=("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\S*)\s*/);
            if (!arg) break;
            opts[arg[1]]=expand(unquote(arg[2]));value=value.slice(arg[0].length);
          }
          const namedValue=()=>value.match(/^("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\S+)(?:\s+([\s\S]*))?$/);
          if (!opts.key && /^(?:set|add)(?:global)?var$/.test(verb)) {
            const pair=namedValue();
            if (!pair) throw new Error('Missing variable');
            opts.key=expand(unquote(pair[1]));
            value=pair[2]??'';
          }
          if (['setlore','setworldbook','upsertlore','setpreset'].includes(verb)) {
            const pair=namedValue();
            if (!pair) throw new Error('Missing name');
            opts.name=expand(unquote(pair[1]));
            value=pair[2]??'';
          }
          value=value?expand(unquote(value)):(key.startsWith(':')?'':pipe);
          if(['run','call','exec'].includes(verb)||key.startsWith(':')) {
            const label=key.startsWith(':')?[match[1].slice(1),value].filter(Boolean).join(' '):String(value);
            pipe=await executeQuick(findQuickReply(label.trim()),opts,false,{abortController:controller},owner);
          } else if(verb==='qr') {
            if(!/^\d+$/.test(String(value)))throw new Error('Missing quick reply index');
            pipe=await executeQuick(quickByIndex.get(Number(value)),opts,true,{abortController:controller},owner);
          } else if(verb==='qr-arg') {
            const fallback=String(value).match(/^([^\s]+)\s+([\s\S]+)$/);
            if(!fallback)throw new Error('Missing argument');
            scope.setMacro('arg::'+fallback[1],unquote(fallback[2]),fallback[1].includes('*'));
            pipe='';
          } else if(verb==='qr-list') {
            const set=quickSets.get(value);
            if(!set)throw new Error('Unknown quick reply set');
            pipe=JSON.stringify(set.qrList.map(row=>row.label));
          } else if(verb==='qr-set-list') {
            pipe=JSON.stringify(visibleQuickSets(value || 'all').map(set=>set.name));
          } else if(verb==='let'||verb==='var') {
            const name=opts.key || value;
            if(!name)throw new Error('Missing variable name');
            if(verb==='let')scope.letVariable(name,opts.key?value:undefined);
            else if(opts.key && (match[2].trim()!==('key='+opts.key) || hasPipe))scope.setVariable(name,value,opts.index,opts.as);
            pipe=stringify(scope.getVariable(name,opts.index));
          } else if(verb==='abort') {
            controller.abort(value,opts.quiet==='true');
            throw new Error('Command aborted');
          } else if (/^(?:xb)?gen(?:raw)?$/.test(verb)) {
            if (verb==='xbgenraw' && !owner?.commands) throw new Error('Missing task binding');
            const ordered=opts.top64 ? decodeTop64(opts.top64) : null;
            const payload={type:'generateRaw',prompt:ordered ? ordered.map(m=>m.content).join('\n\n') : value,
                           messages:ordered,taskID:owner?.commands ? owner.id : '',scope:owner?.scope || 'preset'};
            pipe=await taskGeneration(payload,owner,opts.id,owner?.frameActive);
          } else if (verb==='xbqte' || verb==='task') pipe=stringify(await runTask(value || opts.name,opts.scope));
          else if (verb==='echo') {window.toastr?.[opts.severity || 'info']?.(value);pipe=value;}
          else if (verb==='pass' || verb==='return') pipe=value;
          else if (verb==='setinput' || verb==='appendinput' || verb==='send' || verb==='sendas') {
            const field=document.getElementById('send_textarea');
            pipe=(verb==='appendinput' ? field?.value || '' : '') + value;
            if (field) {field.value=pipe;field.dispatchEvent(new Event('input',{bubbles:true}));}
            post({type:'composeInput',value:pipe});
          } else if (verb==='trigger') {
            post({type:'composeInput',value:document.getElementById('send_textarea')?.value || value});
          } else if (/^(set|get|add|inc|dec|flush)(global)?var$/.test(verb)) {
            const prop = (opts.key || value) + (opts.index ? '.' + opts.index : '');
            if (!prop || ['__proto__','constructor','prototype'].includes(prop)) throw new Error('Invalid variable');
            const scope = {type:verb.includes('global') ? 'global' : 'chat'};
            const vars = helper.getVariables(scope), prev=vars[prop] ?? '';
            if (verb.startsWith('get')) {pipe=stringify(prev);continue;}
            if (verb.startsWith('inc') || verb.startsWith('dec')) pipe=String((Number(prev)||0)+(verb.startsWith('inc')?1:-1));
            else if (verb.startsWith('add')) pipe=isFinite(Number(prev))&&isFinite(Number(value)) ? String(Number(prev)+Number(value)) : String(prev)+value;
            else pipe=value;
            if (verb.startsWith('flush')) {delete vars[prop];pipe='';} else vars[prop]=pipe;
            helper.replaceVariables(vars,scope);
          } else if (verb==='getchatmessages') pipe=JSON.stringify(await helper.getChatMessages(value));
          else if (verb==='getpreset') pipe=JSON.stringify(await helper.getPreset(value));
          else if (verb==='getlorebook') pipe=JSON.stringify(await helper.getWorldbook(value));
          else if (['getchatbook','getcharbook','getglobalbooks','getpersonabook','createentry',
                    'findentry','getentryfield','setentryfield'].includes(verb)) {
            pipe=await worldCommand(verb,opts,value);
          }
          else if (verb==='inject') {
            const position=opts.position||opts.pos||'after_prompt';
            helper.injectPrompts([{id:opts.id||'stscript_inject',role:opts.role||'system',content:value,
              position:position==='chat'?'in_chat':position==='before'?'before_prompt':position,depth:Number(opts.depth??4)}]);
            pipe=value;
          } else if (verb==='flushinject') {
            const id=opts.id||value;
            if (id) helper.uninjectPrompts([id]);
            else post({type:'clearPrompts'});
            pipe='';
          } else if (['setlore','setworldbook','upsertlore'].includes(verb)) {
            const ok=await helper.createWorldbookEntries('default',[{key:[opts.name],content:value}]);
            pipe=ok?value:'';
          } else if (verb==='setpreset') {
            if (readOnlyHistory) rejectRewindEdit();
            const cfg=window.__stOpenAIModule?.oai_settings;
            const entry=cfg?.prompts?.find(p=>p.name===opts.name||p.identifier===opts.name);
            if (!entry || !/^(true|1|on|yes|false|0|off|no)$/i.test(value)) throw new Error('Invalid preset toggle');
            entry.enabled=/^(true|1|on|yes)$/i.test(value);
            for(const group of cfg.prompt_order||[])for(const row of group.order||[]) {
              if(row.identifier===entry.identifier)row.enabled=entry.enabled;
            }
            getContext().saveSettingsDebounced();
            pipe=String(entry.enabled);
          } else {report('command',owner?.id);throw new Error('Unsupported shortcut');}
        }
        scope.pipe=pipe;
        return pipe;
      }
      async function slashResult(s,owner,options={}) {
        const runtime={...options};
        runtime.abortController??=new SlashCommandAbortController();
        try {
          const pipe=await slash(s,owner,runtime);
          return new SlashCommandClosureResult(pipe);
        } catch (_) {
          const signal=runtime.abortController?.signal;
          const result=new SlashCommandClosureResult();
          if(signal?.aborted) {
            result.isAborted=true;result.isQuietlyAborted=!!signal.isQuiet;
            result.abortReason=String(signal.reason??'');
          } else {result.isError=true;result.errorMessage='Shortcut failed';}
          return result;
        }
      }
      const registrationData=new WeakMap();
      let nextRegistration=0, registrationBatch=null;
      const slashKey=s=>String(s??'').replace(/^\//,'').toLowerCase();
      function commandRecord(command) {
        if(!command || typeof command.callback!=='function')return null;
        let record=registrationData.get(command);
        if(!record || record.callback!==command.callback) {
          record={id:String(++nextRegistration),callback:command.callback,source:String(command.source || '')};
          registrationData.set(command,record);
        }
        return record;
      }
      class SlashCommandParser {
        static get commands(){return commands;}
        get commands(){return commands;}
        static addCommand(name,callback,aliases,helpString=''){
          return this.addCommandObject(SlashCommand.fromProps({name,callback,aliases:asList(aliases),helpString}));
        }
        static addCommandObject(command){
          const names=[command.name,...asList(command.aliases)];
          if(names.some(n=>typeof n!=='string'||!n||/[\s|]/.test(n)||/^(?:\/|#|:|parser-flag|breakpoint)/i.test(n)))
            throw new Error('Invalid slash command name');
          return this.addCommandObjectUnsafe(command);
        }
        static addCommandObjectUnsafe(command){
          if(typeof command?.callback!=='function')throw new Error('Invalid slash command callback');
          if(!command.source && registrationBatch)command.source=registrationBatch.source;
          command.isExtension=true;
          command.isThirdParty=true;
          registrationData.delete(command);
          commandRecord(command);
          for(const name of [command.name,...asList(command.aliases)]) {
            const key=slashKey(name);
            if(registrationBatch)registrationBatch.keys.push({key,command,previous:commands[key]});
            commands[key]=command;
          }
          return true;
        }
        parse(text,verifyCommandNames=true,parserFlags={},abortController,debugController) {
          const expression=new SlashCommandClosure();
          expression.rawText=String(text);
          expression.parserFlags=parserFlags;
          expression.abortController=abortController;
          expression.debugController=debugController;
          return expression;
        }
      }
      function registerSlashCommand(name,callback,aliases=[],helpString='') {
        if(!name || typeof callback!=='function')return false;
        return SlashCommandParser.addCommand(slashKey(name),callback,asList(aliases).map(slashKey),helpString);
      }
      function pluginCommandInfo(command){
        const record=commandRecord(command);
        if(!record)return null;
        const name=String(command.name || '');
        if(commands[slashKey(name)]!==command)return null;
        const aliases=asList(command.aliases).filter(alias=>commands[slashKey(alias)]===command).map(String);
        const help=typeof command.helpString==='string'?command.helpString.replace(/<[^>]*>/g,' ').trim():'';
        const args=[...asList(command.namedArgumentList),...asList(command.unnamedArgumentList)].map(arg=>{
          const label=arg?.name?String(arg.name)+'=':'';
          const types=asList(arg?.typeList).join(' / ') || 'string';
          const desc=typeof arg?.description==='string'?' · '+arg.description.replace(/<[^>]*>/g,' ').trim():'';
          return label+types+(arg?.isRequired?' *':'')+(arg?.acceptsMultiple?' …':'')+desc;
        });
        return {name,aliases,help,source:record.source,arguments:args,registrationID:record.id};
      }
      window.__yjPluginCommands=()=>Array.from(new Set(Object.values(commands)),pluginCommandInfo).filter(Boolean);
      window.__yjRunPluginCommand=async (name,raw,registrationID)=>{
        const failed=()=>({pipe:'',isError:true,isAborted:false,errorMessage:'请选择当前页面注册的一条命令。'});
        const command=commands[slashKey(name)],record=commandRecord(command);
        if(!record || command.name!==name || (registrationID!=null && registrationID!==record.id))return failed();
        const script='/'+name+' '+String(raw??'');
        if(splitPipeline(script).length!==1 || /\{:[\s\S]*:\}\(\)/.test(String(raw??'')) || !/^[^\s|\/]+$/.test(name))return failed();
        return slashResult(script,null,{confirmed:record});
      };
      const slashAPI = {
        registerSlashCommand,executeSlashCommands:(s,options)=>slash(s,null,options),
        executeSlashCommandsWithOptions:(s,options)=>slashResult(s,null,options),
        SlashCommandParser,SlashCommand,SlashCommandArgument,SlashCommandNamedArgument,SlashCommandEnumValue,
        SlashCommandScope,SlashCommandClosure,SlashCommandClosureResult,SlashCommandAbortController,SlashCommandAbortSignal,
        SlashCommandScopeVariableExistsError,SlashCommandScopeVariableNotFoundError,
        ARGUMENT_TYPE,enumTypes,enumIcons,commonEnumProviders
      };
      helper.triggerSlash = window.triggerSlash = window.STscript = window.stscript = s=>slash(s,null);
      Object.assign(window,slashAPI);
      // Imported macros have page lifetime. Both generations of the upstream
      // registration API write the same case-insensitive table.
      // Library providers load using ordinary extension ordering. A missing
      // library stays absent so plugins can use their own fallback. Never
      // synthesize a sanitizer, a renderer, or a network-backed module.
      const libraryNames=['lodash','Fuse','DOMPurify','hljs','localforage','Handlebars','css','Bowser',
        'DiffMatchPatch','Readability','isProbablyReaderable','SVGInject','showdown','moment','seedrandom',
        'Popper','droll','morphdom','slideToggle','chalk','yaml','chevrotain','gzipSync','gzip','sha256',
        'JSZip','JSON5','jQuery','marked','zod','Vue','React'];
      const libraryAliases={lodash:'_',DiffMatchPatch:'diff_match_patch',yaml:'YAML',zod:'Zod'};
      const knownLibraries=new Set(libraryNames);
      const supplied=Object.assign(Object.create(null),window.SillyTavern.libs);
      const resolveLibrary=key=>{
        if (own(supplied,key)) return supplied[key];
        if (!knownLibraries.has(key)) return undefined;
        const alias=libraryAliases[key];
        return window[key] ?? (alias ? window[alias] : undefined);
      };
      const libraries=new Proxy(supplied,{
        get:(_,key)=>resolveLibrary(key),
        set:(_,key,value)=>Reflect.set(supplied,key,value),
        has:(_,key)=>own(supplied,key) || resolveLibrary(key)!=null,
        ownKeys:()=>[...new Set([...Reflect.ownKeys(supplied),
          ...libraryNames.filter(key=>Object.isExtensible(supplied) && resolveLibrary(key)!=null)])],
        getOwnPropertyDescriptor(_,key){
          return Object.getOwnPropertyDescriptor(supplied,key) ??
            (Object.isExtensible(supplied) && resolveLibrary(key)!=null?
              {configurable:true,enumerable:true,get:()=>resolveLibrary(key)}:undefined);
        }
      });
      function initLibraryShims(target=window) {
        for (const key of libraryNames) {
          const value=resolveLibrary(key);
          if (value==null) continue;
          const name=libraryAliases[key] || key;
          if (!(name in target)) target[name]=value;
        }
      }
      window.SillyTavern.libs=libraries;
      window.__stLibModule={default:libraries,initLibraryShims:()=>initLibraryShims()};
      for (const name of libraryNames) {
        Object.defineProperty(window.__stLibModule,name,{enumerable:true,get:()=>resolveLibrary(name)});
      }
      function freshUUID() {
        const api=window.crypto;
        if (typeof api?.randomUUID==='function')return api.randomUUID();
        const bytes=api.getRandomValues(new Uint8Array(16));
        bytes[6]=(bytes[6]&15)|64;
        bytes[8]=(bytes[8]&63)|128;
        const hex=Array.from(bytes,n=>n.toString(16).padStart(2,'0')).join('');
        return [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20)].join('-');
      }
      const macroDefs=new Map();
      const enumMap=items=>Object.freeze(Object.fromEntries(items.map(x=>[x.toUpperCase(),x])));
      const MacroCategory=enumMap(['utility','random','names','character','chat','time','variable','prompts','state','misc','uncategorized']);
      const MacroValueType=enumMap(['string','integer','number','boolean','any']);
      const macroKey=k=>typeof k==='string'?k.trim().toLowerCase():'';
      function setDefinition(key,def) {
        const previous=macroDefs.get(key);
        if(registrationBatch)registrationBatch.macros.push({key,def,previous});
        if(def)macroDefs.set(key,def);
        else macroDefs.delete(key);
        return !!previous;
      }
      const MacroRegistry={
        registerMacro(name,options){
          const key=macroKey(name);
          if(!key || /[{}\r\n]/.test(key) || typeof options?.handler!=='function')return null;
          const args=asList(options.unnamedArgs);
          const def={description:'',category:MacroCategory.UNCATEGORIZED,strictArgs:true,...options,
            name:name.trim(),unnamedArgs:args,minArgs:args.filter(x=>!x?.optional).length,maxArgs:args.length,
            source:{name:registrationBatch?.source || 'extension',isExtension:true,isThirdParty:true},
            aliases:asList(options.aliases).map(a=>typeof a==='string'?{alias:a,visible:true}:a)};
          setDefinition(key,def);
          for(const entry of def.aliases) {
            if(entry?.alias)this.registerMacroAlias(def.name,entry.alias,entry);
          }
          return def;
        },
        registerMacroAlias(target,alias,{visible=true}={}){
          const def=this.getPrimaryMacro(target),key=macroKey(alias);
          if(!def || !key || key===macroKey(def.name))return null;
          const row={...def,name:alias.trim(),aliasOf:def.name,aliasVisible:visible};
          setDefinition(key,row);
          return row;
        },
        unregisterMacro(name){return setDefinition(macroKey(name),null);},
        hasMacro:name=>macroDefs.has(macroKey(name)),
        getMacro:name=>macroDefs.get(macroKey(name)),
        getPrimaryMacro(name){
          const row=this.getMacro(name);
          return row?.aliasOf?this.getMacro(row.aliasOf):row;
        },
        getAllMacros({excludeAliases=false,excludeHiddenAliases=false}={}){
          return Array.from(macroDefs.values()).filter(row=>!row.aliasOf ||
            (!excludeAliases && (!excludeHiddenAliases || row.aliasVisible!==false)));
        }
      };
      const legacySubstitute=helper.substituteParams || ctx.substituteParams;
      function normalizeMacroResult(value) {
        if(value && typeof value.then==='function') {
          Promise.resolve(value).catch(()=>{});
          throw new Error('Macro must return synchronously');
        }
        return stringify(value);
      }
      const trimScopedContent=text=>String(text??'').trim();
      // Delimiters are recognized in the original template only. A pipe,
      // double colon or braces returned by a macro are literal output.
      function macroNodes(text){
        const root={args:[[]]},stack=[root];
        let cursor=0;
        const add=(frame,piece)=>frame.args[frame.args.length-1].push(piece);
        for(const match of text.matchAll(/\{\{|\}\}|::/g)){
          const i=match.index,frame=stack[stack.length-1],delimiter=match[0];
          if(i>0 && text[i-1]==='\\')continue;
          if(frame===root && delimiter!=='{{')continue;
          if(i>cursor)add(frame,text.slice(cursor,i));
          cursor=i+2;
          if(delimiter==='{{')stack.push({at:i,args:[[]],rawArgs:[],last:cursor});
          else {
            frame.rawArgs.push(text.slice(frame.last,i));
            if(delimiter==='::'){frame.args.push([]);frame.last=cursor;continue;}
            stack.pop();
            frame.raw=text.slice(frame.at,cursor);
            frame.name=frame.rawArgs.shift().trim();
            add(stack[stack.length-1],frame);
          }
        }
        if(stack.length>1)cursor=stack[1].at;
        if(cursor<text.length)add(root,text.slice(cursor));
        return root.args[0];
      }
      function evaluateMacros(input,env={},options={}){
        if(typeof input!=='string' || !input.includes('{{'))return input;
        const text=input,offset=options.contextOffset??0;
        const chain=options.chain??new Set();
        function render(nodes,builtins) {
          const pairs=new Map(),opened=new Map();
          for(let i=0;i<nodes.length;i++) {
            const node=nodes[i];
            if(typeof node==='string')continue;
            const key=macroKey(node.name);
            if(key.startsWith('/')) {
              const from=opened.get(key.slice(1))?.pop();
              if(from!=null)pairs.set(from,i);
            } else if(macroDefs.has(key)) {
              if(!opened.has(key))opened.set(key,[]);
              opened.get(key).push(i);
            }
          }
          let output='';
          for(let i=0;i<nodes.length;i++) {
            const node=nodes[i];
            if(typeof node==='string'){output+=node;continue;}
            const def=MacroRegistry.getMacro(node.name);
            if(!def) {
              const token='{{'+node.args.map(parts=>render(parts,builtins)).join('::')+'}}';
              if(builtins && own(env,node.name)) {
                const value=env[node.name];
                output+=normalizeMacroResult(typeof value==='function'?value():value);
              } else if (builtins && selectedName!==undefined && node.name.toLowerCase()==='char') {
                output+=currentCharacterName();
              } else output+=builtins && legacySubstitute?legacySubstitute.call(helper,token):token;
              continue;
            }
            const end=pairs.get(i),isScoped=end!=null;
            const rawOriginal=isScoped?text.slice(node.at,nodes[end].at+nodes[end].raw.length):node.raw;
            const rawArgs=node.rawArgs.slice();
            const resolve=(v,{offsetDelta=0}={})=>evaluateMacros(v,env,{chain,contextOffset:offset+node.at+offsetDelta,builtins:true});
            const args=node.args.slice(1).map((parts,n)=>def.delayArgResolution?rawArgs[n]:render(parts,true));
            if(isScoped) {
              const inner=text.slice(node.at+node.raw.length,nodes[end].at);
              rawArgs.push(inner);
              args.push(def.delayArgResolution?inner:render(nodes.slice(i+1,end),true));
              i=end;
            }
            const list=def.list?args.slice(def.maxArgs):null;
            if(def.strictArgs!==false && (args.length<def.minArgs || (!def.list && args.length>def.maxArgs) ||
              (list && (list.length<(def.list.min??0) || list.length>(def.list.max??Infinity))))) {
              output+=rawOriginal;
              continue;
            }
            if(chain.has(rawOriginal)){output+=rawOriginal;continue;}
            chain.add(rawOriginal);
            try {
              const context={name:def.name,args,unnamedArgs:args.slice(0,def.maxArgs),list,namedArgs:null,
                flags:{},isScoped,raw:rawOriginal.slice(2,-2),rawOriginal,rawArgs,env,globalOffset:offset+node.at,
                range:{start:node.at,end:node.at+rawOriginal.length},normalize:normalizeMacroResult,
                trimContent:trimScopedContent,resolve,warn:()=>report('macro',def.source?.name)};
              output+=normalizeMacroResult(def.handler(context));
            } catch (_) {
              report('macro',def.source?.name);
              output+=rawOriginal;
            } finally {chain.delete(rawOriginal);}
          }
          return output;
        }
        return render(macroNodes(text),options.builtins!==false);
      }
      class MacrosParser {
        static registerMacro(name,value,description=''){
          if(!macroKey(name) || /[{}]/.test(name))return;
          return MacroRegistry.registerMacro(name,{description,legacy:value,
            handler:()=>{
              if(typeof value!=='function')return value;
              try {return value(freshUUID());}
              catch (_) {report('macro',registrationBatch?.source || 'extension');return '';}
            }});
        }
        static unregisterMacro(name){return MacroRegistry.unregisterMacro(name);}
        static has(name){return MacroRegistry.hasMacro(name);}
        static get(name){const def=MacroRegistry.getMacro(name);return def?.legacy??def?.handler;}
        static *[Symbol.iterator](){
          for(const def of MacroRegistry.getAllMacros({excludeHiddenAliases:true}))yield {key:def.name,description:def.description};
        }
        static sanitizeMacroValue(value){return normalizeMacroResult(value);}
      }
      const MacroEngine={evaluate:evaluateMacros,normalizeMacroResult,trimScopedContent};
      const macros={registry:MacroRegistry,category:MacroCategory,valueType:MacroValueType,engine:MacroEngine,
        register:MacroRegistry.registerMacro.bind(MacroRegistry),registerAlias:MacroRegistry.registerMacroAlias.bind(MacroRegistry)};
      const macroAPI={MacrosParser,MacroRegistry,MacroCategory,MacroValueType,MacroEngine,macros,
        registerMacro:MacrosParser.registerMacro,unregisterMacro:MacrosParser.unregisterMacro,
        substituteParams:(text,env)=>evaluateMacros(text,env && typeof env==='object'?env:{}),
        substituteParamsExtended:(text,env)=>evaluateMacros(text,env && typeof env==='object'?env:{})};
      window.__stMacrosModule=macroAPI;
      Object.assign(window,macroAPI);
      Object.assign(helper,{substituteParams:macroAPI.substituteParams,substitudeMacros:macroAPI.substituteParams,
        substituteMacros:macroAPI.substituteParams,registerMacro:macroAPI.registerMacro,unregisterMacro:macroAPI.unregisterMacro});
      function applyPluginMacros(messages) {
        if(!macroDefs.size || !Array.isArray(messages))return;
        const expand=text=>evaluateMacros(text,{}, {builtins:false});
        for(const row of messages) {
          if(!row || !['system','developer','user','assistant'].includes(row.role))continue;
          if(typeof row.content==='string')row.content=expand(row.content);
          else if(Array.isArray(row.content))for(const part of row.content) {
            if(part?.type==='text' && typeof part.text==='string')part.text=expand(part.text);
          }
        }
      }
      const frames=new Map();
      function helperFrame(item,src) {
        if (!item.helper || !/\bframeElement\b|\bDecompressionStream\b|\bparent\.document\b/.test(src)) return null;
        const id=String(item.helper.id || item.id),key=contextKey(item.scope,id);
        frames.get(key)?.close();
        const stops=new Set();
        let element,observer,closed=false;
        const close=()=>{
          if (closed) return;
          closed=true;
          frames.delete(key);
          observer?.disconnect();
          for(const stop of stops) {try {stop();} catch (_) {}}
          stops.clear();
          element?.remove();
        };
        try {
          element=document.createElement('iframe');
          element.title=String(item.name || item.helper.name || id);
          element.name='script-'+id;
          element.dataset.scriptId=id;
          element.referrerPolicy='no-referrer';
          element.setAttribute('sandbox','allow-same-origin allow-scripts');
          Object.assign(element.style,{display:'block',width:'100%',height:'0px',border:'0'});
          document.body.appendChild(element);
          const realm=element.contentWindow;
          if (!realm?.document?.body) throw new Error('Unavailable frame');
          // A blank child inherits this page's origin and network policy. Keep
          // the bridge in the main frame and give the child only its JS APIs.
          const build=realm.Function('return Object.getPrototypeOf(async function(){}).constructor')();
          realm.document.body.style.margin='0';
          let last='0px';
          const resize=(height,force=false)=>{
            if (closed || (!force && element.style.height!==last)) return;
            const measured=height ?? Math.max(realm.document.body.scrollHeight || 0,
              realm.document.body.getBoundingClientRect?.().height || 0);
            if (!Number.isFinite(measured) || measured<0 || (force && measured===0)) return;
            last=Math.ceil(measured)+'px';
            element.style.height=last;
          };
          if (typeof ResizeObserver==='function') {
            observer=new ResizeObserver(entries=>{
              if (entries[0]) resize(entries[0].contentRect.height);
            });
            observer.observe(realm.document.body);
          }
          const row={realm,build,close,stops,resize,active:()=>!closed && element.isConnected!==false && frames.get(key)===row};
          frames.set(key,row);
          realm.addEventListener?.('pagehide',close,{once:true});
          return row;
        } catch (_) {close();if (!/\bDecompressionStream\b/.test(src)) report('iframe',id);return null;}
      }
      async function setupGzip(frame,item) {
        const target=frame?.realm;
        const has=check=>{try {return !!check();} catch (_) {return false;}};
        if (!target || !has(()=>target.atob && target.Uint8Array && target.Response?.prototype?.text))
          throw new Error('Missing frame stream support');
        const decode=data=>target.Uint8Array.from(target.atob(data),c=>c.charCodeAt(0));
        // Exercise the exact writer/Response chain on two synthetic bytes.
        // A constructor check alone cannot detect unsupported gzip or a stream
        // from the wrong JS realm. Never submit the imported code as a probe.
        let native=false;
        try {
          const stream=new target.DecompressionStream('gzip');
          const writer=stream.writable.getWriter();
          const read=new target.Response(stream.readable).text();
          const [text]=await Promise.all([read,writer.write(decode('H4sIAAAAAAAACov0AgBsXKm8AgAAAA==')),writer.close()]);
          native=text==='YJ';
        } catch (_) {}
        if (!frame.active()) throw new Error('Inactive frame');
        post({type:'helperProbe',fallback:!native,IndexedDB:has(()=>target.indexedDB?.open),
          Worker:has(()=>target.Worker),SharedWorker:has(()=>target.SharedWorker),WebCrypto:has(()=>target.crypto?.subtle)});
        if (native) return;
        const inline = typeof item.gzipToken==='string' && item.gzipToken.length>0;
        if (!target.btoa || !target.ReadableStream || !target.WritableStream || item.moduleURL ||
            item.disabled || (!item.commands && !inline))
          throw new Error('Missing embedded gzip support');
        const platform=target.DecompressionStream;
        // Scoped to this helper's blank child. Only a gzip member already
        // embedded in that enabled helper is accepted by the native verifier.
        class HelperGzip {
          constructor(format) {
            if (format!=='gzip') {
              if (platform) return new platform(format);
              throw new TypeError('Unsupported format');
            }
            const parts=[];
            let output;
            this.readable=new target.ReadableStream({start(c){output=c;}});
            this.writable=new target.WritableStream({
              write(chunk) {
                const bytes=ArrayBuffer.isView(chunk)?new Uint8Array(chunk.buffer,chunk.byteOffset,chunk.byteLength):new Uint8Array(chunk);
                let binary='';
                for (const byte of bytes) binary+=String.fromCharCode(byte);
                parts.push(binary);
              },
              async close() {
                try {
                  if (!frame.active()) throw new Error('Inactive frame');
                  const payload=target.btoa(parts.join(''));
                  parts.length=0;
                  const request={type:'inflateHelper',taskID:item.id,scope:item.scope || 'preset',payload};
                  if (inline) request.gzipToken=item.gzipToken;
                  const result=await call(request);
                  if (!frame.active() || typeof result?.data!=='string') throw new Error('Unavailable helper');
                  output.enqueue(decode(result.data));
                  output.close();
                } catch (_) {
                  if (frame.active()) report('gzip',item.id);
                  output.error(new Error('Helper gzip failed'));
                }
              },
              abort() {parts.length=0;output.error(new Error('Aborted'));}
            });
          }
        }
        Object.defineProperty(target,'DecompressionStream',{configurable:true,writable:true,value:HelperGzip});
      }
      function installFrame(frame,scoped,args) {
        const target=frame.realm;
        for(const name of ['eventOn','eventOnce','eventMakeFirst','eventMakeLast']) {
          const register=scoped[name];
          if (typeof register!=='function') continue;
          scoped[name]=(...values)=>{
            if (!frame.active()) return ()=>{};
            const stop=register(...values);
            if (typeof stop==='function') frame.stops.add(stop);
            return stop;
          };
        }
        const exported={...scoped,...args};
        for(const key of ['window','globalThis','parent']) delete exported[key];
        for(const [key,value] of Object.entries(exported)) {
          try {target[key]=value;} catch (_) {}
        }
        for(const key of ['tavern_events','iframe_events','event_types','eventSource','toastr','XBTasks','__xbManualRunTasks',
          'xiaobaix','promptManager','saveSettingsDebounced','quickReplyApi','executeQuickReplyByName',
          '$','jQuery','__stScriptModule',
          '__stLibModule',
          '__stExtensionsModule',
          '__stContextModule',
          '__stOpenAIModule',
          '__stWorldInfoModule',
          '__stUserModule',
          '__stGroupModule',
          '__stPersonaModule',
          '__stTimeModule',
          '__stPromptModule',
          '__stVariablesModule',
          '__stRequestModule',
          '__stPresetModule',
          '__stStorageModule',
          '__stConstantsModule',
          '__stTagsModule',
          '__stAuthorsNoteModule',
          '__stToolsModule',
          '__stPopupModule',
          '__stPowerUserModule',
          '__stUtilsModule',
          '__stRegexModule',
          '__stSlashModule',
          '__stMacrosModule']) {
          if (key in window) target[key]=window[key];
        }
        initLibraryShims(target);
        target.eventSource={...events,on:scoped.eventOn,once:scoped.eventOnce,
          makeFirst:scoped.eventMakeFirst,makeLast:scoped.eventMakeLast};
        const frameModules=new Map();
        target.__yjWatchHostValue=(key,read)=>{
          if (!frame.active()) return;
          const stop=watchHostValue(key,read);
          if (stop) frame.stops.add(stop);
        };
        for(const [key,props] of Object.entries({
          __stScriptModule:{getContext:args.getContext,eventSource:target.eventSource,
            processCommands:args.getContext().processCommands,
            generateQuietPrompt:args.generateQuietPrompt,executeSlashCommands:args.executeSlashCommands,
            executeSlashCommandsWithOptions:args.executeSlashCommandsWithOptions},
          __stExtensionsModule:{getContext:args.getContext},
          __stRequestModule:{ChatCompletionService:args.getContext().ChatCompletionService},
          __stContextModule:{getContext:args.getContext,default:args.getContext},
          __stSlashModule:{executeSlashCommands:args.executeSlashCommands,executeSlashCommandsWithOptions:args.executeSlashCommandsWithOptions}
        })) {
          const shared=window[key];
          if(!shared)continue;
          const module=Object.defineProperties({},Object.getOwnPropertyDescriptors(shared));
          Object.assign(module,props);
          target[key]=module;
          frameModules.set(shared,module);
        }
        target.__yjImportHost=async address=>{
          if(!frame.active())throw new DOMException('Aborted','AbortError');
          const result=await window.__yjImportHost(address);
          if(!frame.active())throw new DOMException('Aborted','AbortError');
          return frameModules.get(result) || result;
        };
        if (window.fetch) target.fetch=(...values)=>frame.active()?window.fetch(...values):
          Promise.reject(new DOMException('Aborted','AbortError'));
        for (const name of ['alert','prompt','confirm']) {
          if (window[name]) target[name]=(...values)=>frame.active()?window[name](...values):undefined;
        }
        if (window.XMLHttpRequest) target.XMLHttpRequest=window.XMLHttpRequest;
        for (const key of ['localStorage','sessionStorage']) {
          try {Object.defineProperty(target,key,{configurable:true,get:()=>window[key]});} catch (_) {}
        }
      }
      async function execute(item,src) {
        if (item.manual) window.__xbManualRunTasks['task:'+item.id] = Date.now();
        {
          const aliases=variableAPI(item);
          const frame=helperFrame(item,src);
          const owner=frame?{...item,frameActive:frame.active}:item;
          const script=(s,options)=>frame && !frame.active()?Promise.reject(new Error('Inactive script')):slash(s,owner,options);
          const scopedChatService=chatServiceFor(owner);
          const generateRaw=opts=>{
            if (frame && !frame.active()) return Promise.reject(new Error('Inactive script'));
            if (Array.isArray(opts?.prompt))return structuredGeneration(opts,owner);
            if (!item.commands) return original.generateRaw(opts);
            const o=typeof opts==='string'?{prompt:opts}:opts || {};
            const messages=Array.isArray(o.ordered_prompts) ? o.ordered_prompts.map(p=>
              typeof p==='string'?{role:'user',content:p}:p) : [];
            return taskGeneration({type:'generateRaw',taskID:item.id,scope:item.scope,prompt:o.prompt || o.user_input || o.quiet_prompt || '',
                         systemPrompt:o.system_prompt || o.systemPrompt || '',messages},item,o.id,frame?.active);
          };
          const scoped={...helper,...aliases,triggerSlash:script,generateRaw,generate:generateRaw,generateQuietPrompt:generateRaw};
          const ownSlash={executeSlashCommands:script,processCommands:message=>processCommands(message,script),
              executeSlashCommandsWithOptions:(s,options)=>frame && !frame.active()?
                Promise.reject(new Error('Inactive script')):slashResult(s,owner,options)};
          const context=()=>({...baseContext(),...aliases,...ownSlash,ChatCompletionService:scopedChatService,eventSource:frame?.realm.eventSource || events,
                             generateRaw,generateQuietPrompt:generateRaw});
          const args={...aliases,...ownSlash,TavernHelper:scoped,STscript:script,stscript:script,triggerSlash:script,
                      getContext:context,SillyTavern:{...window.SillyTavern,getContext:context},
                      generateRaw,generate:generateRaw,generateQuietPrompt:generateRaw};
          // Script callbacks keep their own helper across awaits. The shared window
          // never stores a mutable "currently running script" or an inferred owner.
          if (item.commands || item.helper) {
            // Scheduled scripts are compiled again for each run. Release the
            // previous run's imported bindings without retiring other tasks
            // or the persistent extension modules on this page.
            if (!frame && item.commands) {
              const key=contextKey(item.scope,item.id), stops=new Set();
              for (const stop of taskBindingStops.get(key) || []) stop();
              taskBindingStops.set(key,stops);
              args.__yjWatchHostValue=(name,read)=>{
                if (taskBindingStops.get(key)!==stops) return;
                const stop=watchHostValue(name,read);
                if (stop) stops.add(stop);
              };
            }
            if (item.commands || window.xiaobaixStreamingGeneration) {
              const localStatus=statusAPI(item);
              Object.defineProperty(args,'xiaobaixStreamingGeneration',{enumerable:true,get:()=>{
                const existing=window.xiaobaixStreamingGeneration;
                return existing && existing!==sharedStatus?existing:localStatus;
              }});
            }
            const viewFor = realm => new Proxy(realm,{
              get(target,key) {
                if (frame && (key==='top' || (target===window && ['window','globalThis','self'].includes(key)))) return args.parent;
                if (own(args,key)) return args[key];
                const value=Reflect.get(target,key,target);
                return typeof value==='function' && !value.prototype ? value.bind(target) : value;
              },
              set(target,key,value) {return Reflect.set(target,key,value,target);}
            });
            args.window=viewFor(frame?.realm || window);
            args.globalThis=args.window;
            if (frame) args.parent=viewFor(window);
            else if (!window.parent || window.parent===window) args.parent=args.window;
          }
          try {
            if (frame) installFrame(frame,scoped,args);
            const gzip=item.helper && /\bDecompressionStream\b/.test(src) && /\bgzip\b/.test(src);
            if (gzip) {
              try {await setupGzip(frame,item);}
              catch (_) {
                if (!frame || frame.active()) report('gzip',item.id);
                frame?.close();
                return;
              }
              if (!frame.active()) return;
            }
            const Build=frame?.build || AsyncFunction;
            // An exported gzip loader is often a small preamble followed by a
            // bare async IIFE. Preserve the Script completion value so startup
            // waits for its decode and indirect eval, without executing it twice.
            const iife=gzip && /\(\s*async\s+function(?:\s+[\w$]+)?\s*\(/.test(src) && /\}\s*\)\s*\(\s*\)\s*;?\s*$/.test(src);
            const body=iife?'return await eval('+JSON.stringify(src)+');':'return await (async function(){\n'+src+'\n}).call(window);';
            const fn=new Build(...Object.keys(args),body);
            return await fn(...Object.values(args));
          } catch (error) {frame?.close();throw error;}
        }
      }

      function registerFunctionTool(def) {
        if (!def || !def.name || typeof def.action !== 'function') throw new Error('Missing tool handler');
        tools.set(String(def.name),def);
      }
      function unregisterFunctionTool(name) {return tools.delete(String(name));}
      const toolAPI={registerFunctionTool,unregisterFunctionTool,isToolCallingSupported:()=>config.toolMode!==false,
                     getFunctionTools:()=>Array.from(tools.values())};
      const localPrompts=Object.create(null), trackedPrompts=new Set();
      function changeExtensionPrompt(id,action,item) {
        if(action==='delete'){post({type:'extensionPromptEdit',id,action});return true;}
        const value=String(item?.value??'');
        if(!value.trim() || item.position===-1)return false;
        const position=typeof item.position==='number'?['after_prompt','in_chat','before_prompt'][item.position]:
          item.position || 'before_prompt';
        const role=typeof item.role==='number'?['system','user','assistant'][item.role]:item.role || 'system';
        const depth=Number(item.depth??0);
        if(!['after_prompt','in_chat','before_prompt'].includes(position) || !['system','user','assistant'].includes(role)
          || !Number.isSafeInteger(depth) || depth<0)return false;
        post({type:'extensionPromptEdit',id,action,content:value,position,role,depth});
        return true;
      }
      // Extensions may snapshot the object, inject temporary prompts, then
      // delete and reassign its entries. Only host-tracked keys can be restored.
      const extensionPrompts=new Proxy(localPrompts,{
        deleteProperty(target,key) {
          const found=own(target,key);
          if(!Reflect.deleteProperty(target,key))return false;
          if(found && trackedPrompts.has(key))changeExtensionPrompt(key,'delete');
          return true;
        },
        set(target,key,item) {
          if(!Reflect.set(target,key,item))return false;
          if(trackedPrompts.has(key))changeExtensionPrompt(key,'restore',item);
          return true;
        }
      });
      const setExtensionPrompt=(key,value,position,depth,scan,role)=>{
        const id=String(key??'').trim();
        if(!id)return false;
        if(position===-1 || !String(value??'').trim())return Reflect.deleteProperty(extensionPrompts,id);
        const item={value,position,depth,scan,role};
        if(!changeExtensionPrompt(id,'set',item))return false;
        // Write directly so the Proxy does not dispatch this assignment twice.
        trackedPrompts.add(id);
        localPrompts[id]=item;
        return true;
      };
      helper.setExtensionPrompt=window.setExtensionPrompt=setExtensionPrompt;
      const getChatMessages=(range,opts={})=>{
        const chat=getContext().chat || [];
        const n=chat.length;
        let first=0,last=n-1;
        const token=String(range ?? '').trim();
        if (token) {
          const parts=token.toLowerCase().match(/^(-?\d+|last)\s*(?:-\s*(-?\d+|last))?$/);
          if (!parts && token!=='*') return [];
          if (parts) {
            const index=i=>i==='last'?n-1:Number(i)<0 ? n+Number(i) : Number(i);
            first=index(parts[1]);last=index(parts[2] ?? parts[1]);
          }
        }
        return chat.flatMap((m,i)=>{
          const role=m.role || (m.is_system?'system':m.is_user?'user':'assistant');
          if (i<first || i>last || (opts?.role && opts.role!=='all' && opts.role!==role)) return [];
          return [bindMessage({...m,role,message_id:i,message:m.mes ?? m.message ?? '',is_hidden:!!m.is_hidden})];
        });
      };
      helper.getChatMessages=window.getChatMessages=getChatMessages;
      if (typeof original.setChatMessages==='function') helper.setChatMessages=window.setChatMessages=items=>{
        const textEdits=[];
        for (const item of Array.isArray(items)?items:[]) {
          if (item?.message_id==null) continue;
          const row=messageAt(item);
          if (readOnlyMessage(row) || readOnlyMessage(item)) {report('hearing','message');continue;}
          if (readOnlyHistory && !pendingUser(row)) rejectRewindEdit();
          if (!messageKey(row) || (item.turn_id && item.turn_id!==row.turn_id) ||
              (item.swipe_id!=null && item.swipe_id!==row.swipe_id) ||
              (typeof item.is_user==='boolean' && item.is_user!==!!row.is_user)) continue;
          const values=item.data ?? item.variables?.[row.swipe_id];
          const value=item.message ?? item.mes;
          if (typeof value==='string' && value!==(row.mes ?? row.message)) {
            if (pendingUser(row)) row.mes=value;
            else textEdits.push({message_id:getContext().chat.indexOf(row),message:value});
          }
          if (dictionary(values)) writeMessage(row,values);
        }
        const result=original.setChatMessages(textEdits);
        for(const edit of textEdits) {
          const row=getContext().chat[edit.message_id];
          if(row?.mes===edit.message)noteDeliveredText(row,edit.message);
        }
        return result;
      };
      if (typeof helper.setChatMessages==='function') helper.setChatMessage=window.setChatMessage=(message,id=-1)=>{
        const patch=typeof message==='string'?{message}:message;
        return helper.setChatMessages([{...patch,message_id:id}]);
      };
      helper.getLastMessageId=window.getLastMessageId=()=>getContext().chat.length-1;
      const catalog={names:[],global:[],character:[],persona:[],chat:[]};
      const cast=config.catalog?.cast?.length?config.catalog.cast:ctx.characters || [];
      const chid=Math.max(0,config.catalog?.cast?.length?cast.findIndex(row=>row.speaker):ctx.characterId ?? 0);
      const characters=cast.map((row,index)=>{
        const fields=index===chid?(config.catalog?.card || {}):{};
        return {...row,...fields,chat:config.session,data:{...row.data,...fields,extensions:{...row.data?.extensions}}};
      });
      const groupId=characters.length>1?config.session:null;
      const groupFields='yuejing_group';
      const groupRoster=characters.map(row=>row.avatar);
      const defaultGroupName=characters.map(row=>row.name).join('、');
      const groups=groupId?[{id:groupId,name:metadata[groupFields]?.name ?? defaultGroupName,
        members:groupRoster.slice(),disabled_members:[],chat_id:config.session,
        extensions:copy(metadata[groupFields]?.extensions || {}),chat_metadata:metadata}]:[];
      const activeGroup=groups[0];
      function requireGroup(id) {
        if(!groupId || id!==groupId || groups[0]!==activeGroup || groups.length!==1 ||
           activeGroup.id!==groupId || activeGroup.chat_id!==config.session ||
           activeGroup.chat_metadata!==metadata || !sameJSON(activeGroup.members,groupRoster) ||
           !sameJSON(activeGroup.disabled_members,[]) || !hasBoundCharacterSelection())
          throw new Error('Use the native cast editor to change group membership or branch');
      }
      async function saveGroupChat(id=groupId) {
        requireGroup(id);
        return saveChat();
      }
      async function editGroup(id,immediately=false,reload=true) {
        requireGroup(id);
        if(readOnlyHistory)rejectRewindEdit();
        if(config.manual || !checkpoint.revision || !dictionary(activeGroup.extensions) ||
           typeof activeGroup.name!=='string' || !activeGroup.name.trim() ||
           Object.keys(activeGroup).some(k=>!['id','name','members','disabled_members','chat_id','extensions','chat_metadata'].includes(k)))
          throw new Error('This group edit is not supported on the current page');
        const desired={name:activeGroup.name,extensions:copy(activeGroup.extensions)};
        const previous=copy(checkpoint.data[groupFields]);
        if(previous || desired.name!==defaultGroupName || Object.keys(desired.extensions).length)
          metadata[groupFields]=desired;
        let ok=false;
        try {
          ok=await saveMetadataDebounced();
          if(!ok || (metadata[groupFields] && !sameJSON(metadata[groupFields],desired)))
            throw new Error('Group data was not saved');
          if(reload) {
            activeGroup.name=checkpoint.data[groupFields]?.name ?? defaultGroupName;
            activeGroup.extensions=copy(checkpoint.data[groupFields]?.extensions || {});
          }
        } catch(error) {
          activeGroup.name=checkpoint.data[groupFields]?.name ?? defaultGroupName;
          activeGroup.extensions=copy(checkpoint.data[groupFields]?.extensions || {});
          throw error;
        }
      }
      // String-valued storage predates the typed ST variable view. Only
      // reconstitute scalar types if the bytes agree with the page's value.
      function storedVariables(fields,scope) {
        const visible=variableView(scope);
        return Object.fromEntries(Object.entries(fields || {}).map(([key,raw])=>{
          if(typeof raw!=='string')throw new Error('Malformed stored variable');
          const text=raw.trim(), hint=visible?.[key];
          if((text.startsWith('{') && text.endsWith('}')) || (text.startsWith('[') && text.endsWith(']')) ||
             ((typeof hint==='number' || typeof hint==='boolean') && JSON.stringify(hint)===raw)) {
            try {return [key,JSON.parse(text)];} catch (_) {}
          }
          return [key,raw];
        }));
      }
      // A plugin can inspect a different on-stage character temporarily.
      // chid, the native hearing projection and all grants stay with the
      // original speaker. Never consult a plugin-edited group membership.
      const roster=characters.map(row=>({row,avatar:row.avatar,name:row.name}));
      let selectedID=chid, selectedName, groupGeneration=null;
      function rosterMember(index) {
        const entry=roster[index];
        if (entry && characters[index]===entry.row && entry.row.avatar===entry.avatar &&
            entry.row.name===entry.name) return entry;
      }
      const selectedCharacter=()=>rosterMember(selectedID)?.row;
      function hasBoundCharacterSelection() {
        return selectedID===chid && (!roster.length || !!rosterMember(chid));
      }
      function currentCharacterName() {
        return selectedName ?? getContext().name2 ?? roster[chid]?.name ?? '';
      }
      function resetCharacterSelection() {
        selectedID=chid;
        selectedName=undefined;
        refreshHostBindings('this_chid','name2');
      }
      function setCharacterId(value) {
        if (value===undefined) {
          selectedID=undefined;
          selectedName='';
        } else {
          const index=value!==null && typeof value==='object'?roster.findIndex(entry=>entry.row===value):
            ['number','bigint','string'].includes(typeof value) && /^(0|[1-9]\d*)$/.test(String(value))?Number(value):-1;
          const entry=Number.isSafeInteger(index) && index>=0?rosterMember(index):undefined;
          if (!entry) throw new RangeError('Only an on-stage character on this page can be selected');
          // The native page starts with a numeric ID. Restoring the owner
          // also restores that type for callers comparing a captured snapshot.
          selectedID=index===chid?chid:String(index);
          selectedName=index===chid?undefined:entry.name;
        }
        refreshHostBindings('this_chid','name2');
      }
      function setCharacterName(value) {
        const entry=rosterMember(selectedID);
        if (typeof value!=='string' || (value!=='' && value!==entry?.name &&
            !(hasBoundCharacterSelection() && value===getContext().name2))) {
          resetCharacterSelection();
          throw new Error('Character name does not match the selected on-stage member');
        }
        selectedName=value;
        refreshHostBindings('name2');
      }
      function beginGroupGeneration(id) {
        resetCharacterSelection();
        groupGeneration=groupId && typeof id==='string' && id?id:null;
        refreshHostBindings('is_group_generating');
      }
      function endGroupGeneration(id) {
        if (!groupGeneration || id!==groupGeneration) return;
        groupGeneration=null;
        resetCharacterSelection();
        refreshHostBindings('is_group_generating');
      }
      const METADATA_KEY='world_info', bookAvatar=characters[chid]?.avatar;
      // Only the current speaker can lend a portrait. Repeated display names
      // are not stable identifiers, and arbitrary files must never become URLs.
      const portrait=config.catalog?.portrait;
      const avatarBadge=(bg,fg)=>'data:image/svg+xml;charset=utf-8,'+encodeURIComponent(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48"><rect width="48" height="48" rx="12" fill="'+bg+'"/>'+
        '<circle cx="24" cy="18" r="8" fill="'+fg+'"/><path d="M9 41a15 13 0 0 1 30 0Z" fill="'+fg+'"/></svg>');
      const default_avatar=avatarBadge('#ede9e0','#837861'), default_user_avatar=avatarBadge('#e5edee','#52767d');
      const getThumbnailUrl=(type,file)=>{
        if(type==='avatar' && file && file===bookAvatar && portrait?.avatar===file &&
           typeof portrait.data==='string' && portrait.data.startsWith('data:image/png;base64,'))return portrait.data;
        return type==='persona' || type==='user'?default_user_avatar:default_avatar;
      };
      if(config.catalog?.portraitUnavailable)report('portrait','host');
      const cardSettings=config.catalog?.cardSharing;
      const cardOwner=characters[chid];
      const pendingFields=new Map();
      const cardFieldAPI={};
      const UNSET_VALUE='__@@UNSET@@__';
      if(config.catalog?.cardSharingUnavailable)report('cardFields','host');
      if(cardSettings?.avatar && cardOwner?.avatar===cardSettings.avatar) {
        const data=cardOwner.data.extensions, revisions={...cardSettings.revisions};
        const permitted=new Set(cardSettings.writable || []);
        const fixedAvatar=cardOwner.avatar;
        const signature=cardSettings.fingerprint;
        for (const [name,value] of Object.entries(cardSettings.fields || {}))
          if(!['__proto__','constructor','prototype'].includes(name))data[name]=copy(value);
        if(permitted.size)cardFieldAPI.writeExtensionField=(id,key,value)=>{
          if(!hasBoundCharacterSelection() || !(id===chid || id===String(chid)) || !permitted.has(key) || value===undefined)
            return Promise.reject(new Error('No write permission for this character field'));
          const deleted=value===UNSET_VALUE;
          const next=deleted?undefined:copy(value);
          const before=pendingFields.get(key) || Promise.resolve();
          const operation=before.then(async()=>{
            const reply=await call({type:'writeCardField',avatar:fixedAvatar,fingerprint:signature,
              field:key,revision:own(revisions,key)?revisions[key]:'',deleted,...(deleted?{}:{value:next})});
            if(!reply?.revision)throw new Error('Field not saved');
            revisions[key]=reply.revision;
            if(reply.deleted)delete data[key];
            else data[key]=copy(reply.value);
          });
          pendingFields.set(key,operation);
          const settle=()=>{if(pendingFields.get(key)===operation)pendingFields.delete(key);};
          operation.then(settle,()=>{settle();report('cardFields','host');});
          return operation;
        };
      }
      const worldInfo={globalSelect:catalog.global,charLore:[]};
      const worldInfoCache=new Map(), awaitingBinding=new Set();
      const loadedWorldbooks=new WeakMap(), convertedWorldbooks=new WeakSet();
      // This is the local speaker's projection, not a server character
      // editor. Its controls never choose the native target or carry a card.
      const speakerBookAvatar=config.catalog?.speakerBookAvatar;
      const projectedBookOwner=()=>!!speakerBookAvatar && hasBoundCharacterSelection() &&
        !!rosterMember(chid) && cardOwner?.avatar===speakerBookAvatar;
      const canRequestPrimary=()=>projectedBookOwner() && !config.manual && !config.rewinding;
      let bookForm;
      function syncSpeakerBookForm() {
        if (!projectedBookOwner() || !document.body || !document.createElement) return false;
        const existing=document.getElementById('form_create');
        if (existing && existing!==bookForm?.form) return false;
        if (!bookForm || !existing) {
          const form=document.createElement('form');
          form.id='form_create';
          form.hidden=true;
          form.setAttribute('data-yj-scope','local_speaker');
          form.addEventListener('submit',event=>event.preventDefault());
          const field=id=>{
            const input=document.createElement('input');
            input.id=id;
            input.type='hidden';
            input.disabled=true;
            input.readOnly=true;
            return form.appendChild(input);
          };
          const book=form.appendChild(document.createElement('span'));
          const greetings=form.appendChild(document.createElement('span'));
          book.id='set_character_world';
          greetings.className='open_alternate_greetings';
          bookForm={form,book,greetings,world:field('character_world'),avatar:field('avatar_url_pole'),
            name:field('character_name_pole')};
          document.body.appendChild(form);
        }
        bookForm.form.setAttribute('actiontype','editcharacter');
        bookForm.world.value=catalog.character[0] || '';
        bookForm.avatar.value=speakerBookAvatar;
        bookForm.name.value=cardOwner.name;
        for (const node of [bookForm.book,bookForm.greetings]) {
          node.setAttribute('data-chid',String(chid));
          if (typeof window.$==='function') window.$(node)?.data?.('chid',String(chid));
        }
        return true;
      }
      function select_selected_character(id,{switchMenu=true}={}) {
        if (switchMenu!==false) throw new Error('The character editor is only available in Tavern');
        if (!(id===chid || id===String(chid)) || !syncSpeakerBookForm())
          throw new Error('Only the current projected speaker is available');
      }
      let boundChatBook='', bindingReceipt=null;
      function applyCatalog(value) {
        for (const key of Object.keys(catalog)) {
          catalog[key].length=0;
          for (const name of value?.[key] || []) if (typeof name==='string') catalog[key].push(name);
        }
        if (cardOwner) cardOwner.data.extensions.world=catalog.character[0] || '';
        syncSpeakerBookForm();
        worldInfo.charLore.length=0;
        if (catalog.character.length>1 && bookAvatar) {
          worldInfo.charLore.push({name:bookAvatar.replace(/\.[^.]+$/,''),extraBooks:catalog.character.slice(1)});
        }
        const name=catalog.chat[0] || '';
        if (value?.confirmedChatBinding===name) awaitingBinding.delete(name);
        // A direct, first POST creates a book before the extension explicitly
        // saves its chat metadata. Don't change the caller's binding mid-write.
        if (!awaitingBinding.has(name)) {
          boundChatBook=name;
          metadata[METADATA_KEY]=name;
        }
        if (bindingReceipt && bindingReceipt.name!==name) bindingReceipt=null;
        worldInfoCache.clear();
      }
      applyCatalog(config.catalog);
      if (speakerBookAvatar && !bookForm) window.__yjHostDOMReady?.then(syncSpeakerBookForm);
      const readCatalog=()=>call({type:'worldbookCatalog',name:config.catalog?.sourceCharacter || getContext().name2});
      async function updateWorldInfoList() {
        const before=JSON.stringify(catalog);
        const result=await readCatalog();
        if (!Array.isArray(result?.names)) throw new Error('World book list unavailable');
        applyCatalog(result);
        if (before!==JSON.stringify(catalog)) await events.emit(types.WORLDINFO_SETTINGS_UPDATED);
        return catalog.names.slice();
      }
      async function bindChatBook(name) {
        if (!name || boundChatBook && boundChatBook!==name) throw new Error('Chat book changed');
        const reply=await call({type:'bindChatWorldbook',name});
        if (reply?.name!==name) throw new Error('Chat book not bound');
        await updateWorldInfoList();
        if (boundChatBook!==name || !catalog.names.includes(name)) throw new Error('Chat book changed');
        return name;
      }
      async function saveWorldMetadata() {
        const name=metadata[METADATA_KEY];
        if (name===boundChatBook) return saveMetadataDebounced();
        if (!awaitingBinding.has(name) || boundChatBook) throw new Error('Only a new chat book can be bound here');
        if (!await saveMetadataDebounced() || metadata[METADATA_KEY]!==name) throw new Error('Metadata changed');
        await bindChatBook(name);
        bindingReceipt={name,avatar:bookAvatar,session:config.session,groupId};
        return true;
      }
      async function verifyChatBinding(group,request) {
        const token=bindingReceipt;
        if (!token || !config.session || token.session!==config.session || token.groupId!==groupId ||
            token.name!==boundChatBook || token.name!==metadata[METADATA_KEY] || !!groupId!==group) return null;
        if (group ? request?.id!==config.session :
            !token.avatar || token.avatar!==characters[chid]?.avatar || request?.avatar_url!==token.avatar ||
              request?.file_name!==config.session) return null;
        bindingReceipt=null;
        const result=await readCatalog();
        if (result?.confirmedChatBinding!==token.name || result.chat?.[0]!==token.name ||
            token.name!==metadata[METADATA_KEY] || token.name!==boundChatBook) return null;
        return [{chat_metadata:{[METADATA_KEY]:token.name},scope:'chat_worldbook_binding_only'}];
      }
      const bookName=name=>String(name || 'default').trim();
      const getWorldbook=name=>call({type:'getWorldbook',name:bookName(name)});
      async function readBookData(name) {
        const rows=await getWorldbook(name);
        if (!Array.isArray(rows)) throw new Error('World book unavailable');
        return {entries:Object.fromEntries(rows.map((row,i)=>[row.uid ?? i,row]))};
      }
      async function loadWorldInfo(name) {
        if (!name || !catalog.names.includes(bookName(name))) return null;
        const data=await readBookData(bookName(name));
        loadedWorldbooks.set(data,{name:bookName(name),deleting:new Map()});
        worldInfoCache.set(bookName(name),copy(data));
        return data;
      }
      async function createNewWorldInfo(value) {
        const name=typeof value==='string'?value.trim():'';
        if (!name || catalog.names.includes(name)) return false;
        const result=await call({type:'createLocalWorldbook',name});
        if (result?.name!==name) throw new Error('World book was not created');
        if (!boundChatBook) awaitingBinding.add(name);
        await updateWorldInfoList();
        if (!catalog.names.includes(name)) throw new Error('World book not found after creation');
        const data={entries:{}};
        worldInfoCache.set(name,copy(data));
        await events.emit(types.WORLDINFO_UPDATED,name,data);
        return true;
      }
      async function deleteWorldInfoEntry(data,uid) {
        if (!dictionary(data?.entries) || !Object.hasOwn(data.entries,uid)) return false;
        const row=data.entries[uid];
        if (!row || row.readonly || String(row.uid)!==String(uid)) return false;
        if (row._yjNew && !row.id && !row._yjRevision) {
          delete data.entries[uid];
          return true;
        }
        const loaded=loadedWorldbooks.get(data);
        if (!loaded || !row.id || !row._yjRevision || loaded.deleting.has(String(uid)))
          throw new Error('Reload the world book before deleting an entry');
        const id=row.id, revision=row._yjRevision;
        const result=await call({type:'reviewWorldbookDeletion',name:loaded.name,id,uid:Number(uid),revision});
        if (!result || !result.approval) return false;
        if (data.entries[uid]!==row || row.id!==id || row._yjRevision!==revision || loaded.deleting.has(String(uid)))
          throw new Error('World entry changed during review');
        loaded.deleting.set(String(uid),{id,revision,approval:result.approval});
        delete data.entries[uid];
        return true;
      }
      const saving=new Set();
      async function writeEntries(name,entries,replace=false,loaded=null,deleting=new Map()) {
        name=bookName(name);
        if (!name || !Array.isArray(entries) || entries.some(x=>!x || typeof x!=='object')) throw new Error('Invalid world book');
        const request={type:'upsertWorldbookEntries',name,entries};
        if (replace) {
          const incoming=new Set(entries.map(row=>String(row.uid ?? row.id)));
          const current=loaded || await getWorldbook(name);
          for (const [uid,item] of deleting) {
            const row=current.find(row=>String(row.uid)===uid);
            if (!row || incoming.has(uid) || row.id!==item.id || row._yjRevision!==item.revision)
              throw new Error('Reviewed world entry has changed');
          }
          if (current.some(row=>!incoming.has(String(row.uid)) && !incoming.has(String(row.id)) && !deleting.has(String(row.uid)))) {
            throw new Error('Delete entries in the workshop');
          }
          if (deleting.size) request.deleteApprovals=Array.from(deleting.values(),item=>item.approval);
        }
        const ok=await call(request);
        if (!ok) throw new Error('World book unavailable');
        deleting.clear();
        if (!saving.has(name)) {
          saving.add(name);
          try {
            const committed=await readBookData(name);
            for (const row of entries) {
              const saved=committed.entries[row.uid];
              if (saved?._yjRevision && (!row.id || row.id===saved.id)) {
                try {Object.assign(row,copy(saved));delete row._yjNew;} catch (_) {}
              }
            }
            await updateWorldInfoList();
            worldInfoCache.set(name,copy(committed));
            await events.emit(types.WORLDINFO_UPDATED,name,committed);
          } catch (_) {report('worldbookRefresh','host');}
          finally {saving.delete(name);}
        }
        return true;
      }
      async function saveWorldInfo(name,book) {
        if (typeof name!=='string' || !name.trim() || !book?.entries || typeof book.entries!=='object')
          throw new Error('Invalid world book');
        name=bookName(name);
        const loaded=loadedWorldbooks.get(book);
        if (loaded && loaded.name!==name) throw new Error('World book changed');
        const rows=Object.entries(book.entries).map(([index,row])=>{
          if (!dictionary(row)) throw new Error('Invalid entry');
          if (row.uid==null) row.uid=Number(index);
          if (!Number.isSafeInteger(Number(row.uid)) || Number(row.uid)<0) throw new Error('Invalid UID');
          return row;
        });
        if (convertedWorldbooks.has(book) && !catalog.names.includes(name) && !await createNewWorldInfo(name))
          throw new Error('World book unavailable');
        const creating=!catalog.names.includes(name);
        if (creating) {
          if (boundChatBook || !rows.length || !rows.every(row=>row._yjNew===true && !row.id))
            throw new Error('Only a newly created chat book is allowed');
        }
        if (new Set(rows.map(row=>Number(row.uid))).size!==rows.length) throw new Error('Duplicate UID');
        const existing=await readBookData(name);
        if (convertedWorldbooks.has(book) && Object.keys(existing.entries).length)
          throw new Error('Import into a new local world book instead of overwriting this one');
        for (const row of rows) {
          const previous=existing.entries[row.uid];
          if (convertedWorldbooks.has(book)) row._yjNew=true;
          if (previous && row._yjNew) throw new Error('World entry already exists');
          if (previous?.characterFilter && !Object.hasOwn(row,'characterFilter') && previous._yjRevision===row._yjRevision)
            row.characterFilter=null;
        }
        if (creating) awaitingBinding.add(name);
        try {
          const ok=await writeEntries(name,rows,true,Object.values(existing.entries),loaded?.deleting);
          convertedWorldbooks.delete(book);
          return ok;
        }
        catch (error) {
          if (creating) awaitingBinding.delete(name);
          throw error;
        }
      }
      const newWorldInfoEntryTemplate={
        key:[],keysecondary:[],comment:'',content:'',constant:false,vectorized:false,selective:true,selectiveLogic:0,
        addMemo:false,order:100,position:0,disable:false,ignoreBudget:false,excludeRecursion:false,preventRecursion:false,
        matchPersonaDescription:false,matchCharacterDescription:false,matchCharacterPersonality:false,
        matchCharacterDepthPrompt:false,matchScenario:false,matchCreatorNotes:false,delayUntilRecursion:0,
        probability:100,useProbability:true,depth:4,outletName:'',group:'',groupOverride:false,groupWeight:100,
        scanDepth:null,caseSensitive:null,matchWholeWords:null,useGroupScoring:null,automationId:'',role:0,
        sticky:null,cooldown:null,delay:null,triggers:[]
      };
      // Character-book input belongs to the caller. The host never opens a
      // card archive or exposes another member's embedded book for conversion.
      function convertCharacterBook(book) {
        if (!Array.isArray(book?.entries)) throw new TypeError('Expected character book entries');
        const result={entries:{},originalData:book};
        const extensionFields={
          exclude_recursion:'excludeRecursion',prevent_recursion:'preventRecursion',
          delay_until_recursion:'delayUntilRecursion',probability:'probability',useProbability:'useProbability',
          depth:'depth',selectiveLogic:'selectiveLogic',outlet_name:'outletName',group:'group',group_override:'groupOverride',
          group_weight:'groupWeight',scan_depth:'scanDepth',case_sensitive:'caseSensitive',match_whole_words:'matchWholeWords',
          use_group_scoring:'useGroupScoring',automation_id:'automationId',role:'role',vectorized:'vectorized',sticky:'sticky',
          cooldown:'cooldown',delay:'delay',match_persona_description:'matchPersonaDescription',
          match_character_description:'matchCharacterDescription',match_character_personality:'matchCharacterPersonality',
          match_character_depth_prompt:'matchCharacterDepthPrompt',match_scenario:'matchScenario',
          match_creator_notes:'matchCreatorNotes',triggers:'triggers',ignore_budget:'ignoreBudget'
        };
        book.entries.forEach((entry,index)=>{
          if (!dictionary(entry)) throw new TypeError('Invalid character book entry');
          if (entry.id===undefined) entry.id=index;
          if (typeof entry.id!=='number' && !(typeof entry.id==='string' && /^\d+$/.test(entry.id)))
            throw new Error('Invalid UID');
          const uid=Number(entry.id);
          if (!Number.isSafeInteger(uid) || uid<0 || Object.hasOwn(result.entries,uid)) throw new Error('Invalid or duplicate UID');
          const ext=dictionary(entry.extensions)?entry.extensions:{};
          const row={...copy(newWorldInfoEntryTemplate),uid,key:copy(entry.keys || []),keysecondary:copy(entry.secondary_keys || []),
            comment:entry.comment || '',content:entry.content ?? '',constant:!!entry.constant,selective:!!entry.selective,
            order:entry.insertion_order ?? newWorldInfoEntryTemplate.order,
            position:ext.position ?? (entry.position==='before_char'?0:1),disable:!entry.enabled,addMemo:!!entry.comment,
            displayIndex:ext.display_index ?? index,delayUntilRecursion:false,extensions:copy(ext)};
          for (const [old,key] of Object.entries(extensionFields)) {
            const value=ext[old] ?? ext[key];
            if (value!=null) row[key]=copy(value);
          }
          result.entries[uid]=row;
        });
        convertedWorldbooks.add(result);
        return result;
      }
      async function reloadEditor(file,loadIfNotSelected=false) {
        if (loadIfNotSelected) report('worldbookEditor','host');
        if (typeof file!=='string' || !catalog.names.includes(file)) return false;
        try {
          const previous=worldInfoCache.get(file);
          const data=await loadWorldInfo(file);
          if (previous && JSON.stringify(previous)!==JSON.stringify(data) && !saving.has(file)) {
            saving.add(file);
            try {await events.emit(types.WORLDINFO_UPDATED,file,data);}
            finally {saving.delete(file);}
          }
          // Cache refresh only. The native workshop has no selected DOM editor.
          return loadIfNotSelected ? false : undefined;
        } catch (_) {report('worldbookRefresh','host');return false;}
      }
      async function charUpdatePrimaryWorld(name) {
        if (!hasBoundCharacterSelection()) throw new Error('Only the projected speaker has a character binding');
        const result=await readCatalog();
        if (!Array.isArray(result?.character) || !name || !result.names?.includes(name))
          throw new Error('World book unavailable');
        const previous=result.character[0] || '';
        if (previous===name) { applyCatalog(result); return; }
        if (!canRequestPrimary() || result.speakerBookAvatar!==speakerBookAvatar ||
            result.global?.includes(name) || result.persona?.includes(name) || result.confirmedChatBinding===name)
          throw new Error('Read-only character binding. Change the character book in the workshop');
        if ((catalog.character[0] || '')!==previous) throw new Error('Character binding changed. Refresh the world book list');
        const saved=await call({type:'bindCharacterWorldbook',name,previous,avatar:speakerBookAvatar,session:config.session});
        if (!canRequestPrimary() || saved?.name!==name) throw new Error('Speaker book binding was not confirmed');
        const latest=await readCatalog();
        if (!canRequestPrimary() || latest?.speakerBookAvatar!==speakerBookAvatar ||
            latest.character?.[0]!==name || !latest.names?.includes(name))
          throw new Error('Speaker book changed after review');
        applyCatalog(latest);
        await events.emit(types.WORLDINFO_SETTINGS_UPDATED);
      }
      async function onWorldInfoChange(options,text) {
        const current=await readCatalog();
        if (!Array.isArray(current?.global) || options==='__notSlashCommand__' || typeof text!=='string')
          throw new Error('Read-only global world book selection');
        const enabled=new Set(current.global.map(name=>name.toLowerCase()));
        const requested=text.split(',').map(value=>value.trim().toLowerCase()).filter(Boolean);
        const action=options?.state || 'on';
        if (!['on','off','toggle'].includes(action) || (!requested.length && enabled.size) ||
            requested.some(name=>!current.names?.some(item=>item.toLowerCase()===name) ||
              (action==='toggle' || enabled.has(name)!==(action==='on'))))
          throw new Error('Read-only global world book selection. Use the workshop');
        applyCatalog(current);
        return '';
      }
      async function checkWorldInfo(chat,maxContext,isDryRun,globalScanData={}) {
        const size=Number(maxContext ?? getContext().maxContext);
        if (!Array.isArray(chat) || chat.some(item=>typeof item!=='string') || !Number.isFinite(size) || size<=0)
          throw new TypeError('Expected newest-first messages and a positive context window');
        const scan={trigger:globalScanData?.trigger || 'normal'};
        for (const key of ['personaDescription','characterDescription','characterPersonality','characterDepthPrompt',
                           'scenario','creatorNotes']) {
          if (typeof globalScanData?.[key]==='string') scan[key]=globalScanData[key];
        }
        const characterBooks=hasBoundCharacterSelection()?catalog.character:[];
        const names=[...new Set([...catalog.global,...catalog.persona,...characterBooks,metadata[METADATA_KEY]].filter(Boolean))];
        const rows=await call({type:'previewWorldbook',names,chat,scan,budget:Math.round(size*0.25)||1});
        if (!Array.isArray(rows)) throw new Error('World book preview unavailable');
        const before=[],after=[],EMEntries=[],WIDepthEntries=[],ANBeforeEntries=[],ANAfterEntries=[];
        const outlets=new Map();
        for (const row of [...rows].sort((a,b)=>b.order-a.order)) {
          const content=getRegexedString(row.content,regexPlacement.WORLD_INFO,
            {depth:row.position===4?row.depth:null,isMarkdown:false,isPrompt:true});
          if (!content) continue;
          switch (row.position) {
            case 0: before.unshift(content);break;
            case 1: after.unshift(content);break;
            case 2: ANBeforeEntries.unshift(content);break;
            case 3: ANAfterEntries.unshift(content);break;
            case 4: {
              const depth=row.depth ?? 4,role=row.role ?? 0;
              let group=WIDepthEntries.find(item=>item.depth===depth && item.role===role);
              if (!group) {group={depth,role,entries:[]};WIDepthEntries.push(group);}
              group.entries.unshift(content);break;
            }
            case 5: case 6: EMEntries.unshift({position:row.position-5,content});break;
            case 7:
              if (row.outletName) {
                if (!outlets.has(row.outletName)) outlets.set(row.outletName,[]);
                outlets.get(row.outletName).push(content);
              }
              break;
          }
        }
        return {worldInfoBefore:before.join('\n'),worldInfoAfter:after.join('\n'),EMEntries,WIDepthEntries,
          ANBeforeEntries,ANAfterEntries,outletEntries:Object.fromEntries(outlets),allActivatedEntries:new Set(rows),
          yjReadOnly:true};
      }
      function getFreeWorldEntryUid(data) {
        if (!data?.entries || typeof data.entries!=='object') return null;
        const ids=new Set(Object.values(data.entries).map(row=>Number(row?.uid)));
        const deleting=loadedWorldbooks.get(data)?.deleting;
        let uid=0;
        while (Object.hasOwn(data.entries,uid) || ids.has(uid) || deleting?.has(String(uid))) uid++;
        return uid;
      }
      function createWorldInfoEntry(_name,data) {
        const uid=getFreeWorldEntryUid(data);
        if (uid===null) return;
        const entry={...copy(newWorldInfoEntryTemplate),uid,_yjNew:true};
        data.entries[uid]=entry;
        return entry;
      }
      const originalWIDataKeyMap={key:'keys',keysecondary:'secondary_keys',order:'insertion_order',
        comment:'comment',constant:'constant',content:'content',enabled:'enabled',selective:'selective',selectiveLogic:'selectiveLogic'};
      for (const field of Object.keys(newWorldInfoEntryTemplate).concat('displayIndex')) {
        if (!Object.hasOwn(originalWIDataKeyMap,field) && !['disable','addMemo','group','useProbability','outletName'].includes(field))
          originalWIDataKeyMap[field]='extensions.'+field.replace(/[A-Z]/g,c=>'_'+c.toLowerCase());
      }
      // Extensions may bring their own portable originalData. Never expose the
      // original imported book or accept arbitrary key paths into host objects.
      const allowedSourceKeys=new Set([...Object.values(originalWIDataKeyMap),'extensions.useProbability','character_filter']);
      function setWIOriginalDataValue(data,uid,path,value) {
        if (!allowedSourceKeys.has(path) || !Array.isArray(data?.originalData?.entries)) return;
        const row=data.originalData.entries.find(item=>String(item?.uid)===String(uid));
        if (!dictionary(row)) return;
        const [key,child]=path.split('.');
        if (child) {
          if (!dictionary(row[key])) row[key]={};
          row[key][child]=copy(value);
        } else row[key]=copy(value);
      }
      const getWorldInfoSettings=()=>({world_info:worldInfo,world_info_depth:4,world_info_min_activations:0,
        world_info_budget:25,world_info_budget_cap:0,world_info_recursive:true,world_info_case_sensitive:false,
        world_info_match_whole_words:false,yjReadOnlyBindings:!canRequestPrimary(),yjReadOnlyScan:true,
        yjReadOnlyGlobalBindings:true,yjLocalSpeakerBinding:canRequestPrimary()});
      const worldList=value=>{
        const text=String(value ?? '').trim();
        if (!text) return [];
        if (text.startsWith('[')) {
          let parsed;
          try {parsed=JSON.parse(text);} catch (_) {}
          if (Array.isArray(parsed)) return parsed.map(String);
        }
        return text.split(',').map(s=>s.trim()).filter(Boolean);
      };
      const worldBool=value=>/^(true|yes|on|1)$/i.test(String(value).trim());
      const worldAliases={keys:'key',keywords:'key',secondary_keys:'keysecondary',secondaryKeys:'keysecondary',
        secondaryKeywords:'keysecondary',insertionOrder:'order',generation_types:'triggers',
        name:'comment',priority:'order',insertion_order:'order',exclude_recursion:'excludeRecursion',
        prevent_recursion:'preventRecursion',selective_logic:'selectiveLogic',scan_depth:'scanDepth'};
      function fieldForWorldEntry(key) {
        if (Object.hasOwn(worldAliases,key)) return worldAliases[key];
        key=key.replace(/_([a-z])/g,(_,c)=>c.toUpperCase());
        if (Object.hasOwn(newWorldInfoEntryTemplate,key) || key==='enabled' || key==='uid') return key;
        throw new Error('Unknown world book field');
      }
      function worldFieldValue(key,value) {
        const initial=newWorldInfoEntryTemplate[key];
        if (Array.isArray(initial)) return worldList(value);
        if (initial===null && (value==='' || value==='null')) return null;
        if (typeof initial==='boolean' || ['caseSensitive','matchWholeWords','useGroupScoring','enabled'].includes(key))
          return worldBool(value);
        if (typeof initial==='number' || initial===null) {
          const number=Number(value);
          if (!Number.isSafeInteger(number)) throw new Error('Invalid world book number');
          return number;
        }
        return String(value ?? '');
      }
      async function worldCommand(verb,opts,value) {
        const create=opts.create===undefined?verb==='getchatbook':worldBool(opts.create);
        if (verb==='getglobalbooks') return JSON.stringify(catalog.global);
        if (verb==='getpersonabook') {
          if (create && !catalog.persona.length) throw new Error('Bind a persona book in the workshop');
          return catalog.persona[0] || '';
        }
        if (verb==='getcharbook') {
          if (!hasBoundCharacterSelection()) return '';
          const who=characters[chid];
          if (value && ![who?.name,who?.avatar,getCharaFilename(chid),String(chid)].includes(value)) return '';
          if (create && !catalog.character.length) throw new Error('Bind a character book in the workshop');
          if (opts.type==='all') return JSON.stringify(catalog.character);
          if (opts.type==='additional') return JSON.stringify(catalog.character.slice(1));
          return catalog.character[0] || '';
        }
        if (verb==='getchatbook') {
          if (boundChatBook || !create) return boundChatBook;
          const base=String(opts.name || '').trim() || 'Chat Book '+String(config.session).replace(/[^a-z0-9 -]/gi,'_');
          let name=base,n=1;
          while (catalog.names.includes(name)) name=base+' ('+(n++)+')';
          return bindChatBook(name);
        }
        const name=String(opts.file || '').trim();
        if (!name || !catalog.names.includes(name)) throw new Error('World book unavailable');
        const data=await loadWorldInfo(name);
        if (!data?.entries) throw new Error('World book unavailable');
        if (verb==='createentry') {
          const row=createWorldInfoEntry(name,data);
          if (opts.key) {row.key=[opts.key];row.comment=opts.key;row.addMemo=true;}
          row.content=String(value ?? '');
          await writeEntries(name,[row]);
          return String(row.uid);
        }
        const field=fieldForWorldEntry(opts.field || (verb==='findentry'?'key':'content'));
        const read=row=>field==='enabled'?!row.disable:row[field] ?? newWorldInfoEntryTemplate[field];
        if (verb==='findentry') {
          const needle=String(value).toLowerCase();
          const match=Object.values(data.entries).find(row=>[read(row)].flat().some(v=>String(v).toLowerCase()===needle));
          return match?String(match.uid):'';
        }
        const row=data.entries[String(opts.uid ?? value)];
        if (!row || !Object.hasOwn(data.entries,String(opts.uid ?? value))) throw new Error('Unknown entry UID');
        if (verb==='getentryfield') return stringify(read(row));
        if (opts.uid===undefined || field==='uid' || row.readonly) throw new Error('Read-only world entry');
        const replacement=worldFieldValue(field,value);
        if (field==='enabled') row.disable=!replacement;
        else row[field]=replacement;
        await writeEntries(name,[row]);
        return '';
      }
      const charBooks=()=>hasBoundCharacterSelection()?{primary:catalog.character[0] || null,additional:catalog.character.slice(1)}:
        {primary:null,additional:[]};
      const worldAPI={
        loadWorldInfo,saveWorldInfo,updateWorldInfoList,createWorldInfoEntry,getWorldInfoSettings,
        createNewWorldInfo,deleteWorldInfoEntry,convertCharacterBook,checkWorldInfo,
        reloadEditor,charUpdatePrimaryWorld,onWorldInfoChange,
        getWorldbook, getLorebookEntries:getWorldbook,getWorldbookNames:()=>catalog.names.slice(),
        getGlobalWorldbookNames:()=>catalog.global.slice(),getCharWorldbookNames:charBooks,getCharLorebooks:charBooks,
        getChatWorldbookName:()=>boundChatBook || null,
        getPersonaWorldbookName:()=>catalog.persona[0] || null,
        getLorebookSettings:()=>({selected_global_lorebooks:catalog.global.slice()}),
        createWorldbookEntries:(name,rows)=>writeEntries(name,Array.isArray(rows)?rows:[rows]),
        setLorebookEntries:(name,rows)=>writeEntries(name,rows),
        replaceWorldbook:(name,rows)=>writeEntries(name,rows,true),
        createWorldbook:async(name,rows)=>{
          if (catalog.names.includes(bookName(name)) || !rows?.length) return false;
          return writeEntries(name,rows);
        },
        updateWorldbookWith:async(name,fn)=>{
          const rows=await getWorldbook(name);
          if (typeof fn!=='function') return rows;
          const result=(await fn(rows)) ?? rows;
          await writeEntries(name,result,true);
          return result;
        }
      };
      const getCharacter=id=>{
        if (id==null || id==='current') return selectedCharacter();
        if (Number.isInteger(id) || /^\d+$/.test(String(id))) return characters[Number(id)];
        return characters.find(row=>row.name===id || row.avatar===id);
      };
      const getCharaFilename=(id,{manualAvatarKey}={})=>String(manualAvatarKey ?? getCharacter(id)?.avatar ?? '').replace(/\.[^/.]+$/,'');
      const getRequestHeaders=()=>({'Content-Type':'application/json'});
      const manager=()=>getContext().getPresetManager?.() || {};
      const getLoadedPresetName=()=>original.getLoadedPresetName?.() || manager().getSelectedPresetName?.() || '';
      const getPresetManager=()=>({...manager(),getCurrentPresetName:getLoadedPresetName,savePreset});
      const getPresetNames=()=>original.getPresetNames?.() || [getLoadedPresetName()];
      const getPreset=name=>{
        if (name && name!=='current' && name!=='in_use' && name!==getLoadedPresetName()) throw new Error('Only the active preset is available');
        return copy(original.getPreset?.(name) || {});
      };
      const replacePreset=(name,data)=>{
        if (readOnlyHistory) rejectRewindEdit();
        getPreset(name);
        if (!data || typeof data!=='object' || Array.isArray(data)) throw new Error('Invalid preset');
        const draft={};
        for (const key of ['prompts','prompt_order']) if(Array.isArray(data[key])) draft[key]=copy(data[key]);
        if (!Object.keys(draft).length || !original.setPreset) throw new Error('Only prompt edits are supported');
        return original.setPreset(name,draft);
      };
      async function savePreset(name='current',data) {
        if (readOnlyHistory) rejectRewindEdit();
        if (dictionary(name) && data===undefined) {data=name;name='current';}
        const before=getPreset(name);
        const src=data===undefined?before:data;
        if (!dictionary(src) || (!Array.isArray(src.prompts) && !Array.isArray(src.prompt_order)))
          throw new Error('Only prompt edits are supported');
        const prompts=copy(src.prompts ?? before.prompts ?? []);
        const groups=copy(src.prompt_order ?? before.prompt_order ?? []);
        const order=groups?.[0]?.order ?? [];
        const valid=rows=>Array.isArray(rows) && rows.every(row=>typeof row?.identifier==='string' && row.identifier.trim());
        if (!Array.isArray(groups) || groups.length>1 || !valid(order) || !valid(prompts) || !(prompts.length || order.length))
          throw new Error('Invalid prompt group');
        const result=await call({type:'savePreset',name:name||'current',prompts,order});
        if (result?.saved!==true && result?.pending!==true) throw new Error('Preset changed');
        const live=original.getPreset?.(name);
        if (live && sameJSON(live.prompts,before.prompts) && sameJSON(live.prompt_order,before.prompt_order)) {
          live.prompts=prompts;
          live.prompt_order=groups;
        }
        return result;
      }
      const updatePresetWith=async(name,fn)=>{
        const draft=getPreset(name);
        const updated=await fn(draft);
        return replacePreset(name,updated ?? draft);
      };
      function estimateCount(input) {
        const text=typeof input==='string'?input:JSON.stringify(input ?? '');
        let total=0, ascii=0;
        for (const ch of text) {
          if (ch.codePointAt(0)<=127) ascii++;
          else {total+=Math.ceil(ascii/4)+1;ascii=0;}
        }
        return total+Math.ceil(ascii/4);
      }
      const getTokenCountAsync=async (text,padding=0)=>estimateCount(text)+(Number(padding)||0);
      const chatSources=Object.freeze(Object.fromEntries(['openai','custom','claude','makersuite','vertexai',
        'cohere','deepseek','xai','groq','openrouter','mistralai'].map(source=>[source.toUpperCase(),source])));
      function getChatCompletionModel(settings) {
        const state=settings || getContext().chatCompletionSettings || window.__stOpenAIModule?.oai_settings || {};
        const source=state.chat_completion_source || 'openai';
        const key=source==='makersuite'?'google_model':source+'_model';
        return state.model || state[key] || state.openai_model || state.custom_model || config.model || '';
      }
      const sourceIDs={user_input:1,ai_output:2,slash_command:3,world_info:5,reasoning:6};
      const regexPlacement={USER_INPUT:1,AI_OUTPUT:2,SLASH_COMMAND:3,WORLD_INFO:5,REASONING:6};
      let nativeRegexes=config.catalog?.nativeRegexes || [],revision=config.catalog?.regexRevision;
      let characterRegexes=copy(config.catalog?.cardRegexes || []);
      const regexRows=()=>[...nativeRegexes,...(config.catalog?.presetRegexes || []),
        ...(hasBoundCharacterSelection()?characterRegexes:[])];
      function presentRegex(row) {
        const where=row.placement?.length ? row.placement : [1,2];
        const source=Object.fromEntries(Object.entries(sourceIDs).map(([name,id])=>[name,where.includes(id)]));
        const destination={display:row.stages.includes('display'),prompt:row.stages.includes('promptHistory')};
        return {...copy(row),source,destination,scriptName:row.script_name,findRegex:row.find_regex,
          replaceString:row.replace_string,disabled:!row.enabled,run_on_edit:!!row.run_on_edit};
      }
      const scopeName=opts=>{
        const scope=typeof opts==='string'?opts:opts?.scope;
        return scope==='chat'?'session':scope || 'all';
      };
      function getTavernRegexes(opts={}) {
        const scope=scopeName(opts),enabled=opts?.enable_state || 'all';
        return regexRows().filter(row=>(scope==='all' || scope===row.scope) &&
          (enabled==='all' || (enabled==='enabled')===!!row.enabled)).map(presentRegex);
      }
      async function replaceTavernRegexes(rows,opts={}) {
        if(readOnlyHistory)rejectRewindEdit();
        if (scopeName(opts)!=='session' || !config.session || !revision || !Array.isArray(rows) ||
            rows.some(row=>!row || typeof row!=='object' || (row.scope && scopeName(row)!=='session'))) {
          throw new Error('Only an explicit session regex list can be replaced');
        }
        const reply=await call({type:'replaceTavernRegexes',session:config.session,scope:'session',revision,rows:copy(rows)});
        if (!reply?.revision || !Array.isArray(reply.rows)) throw new Error('Regex changes were not saved');
        nativeRegexes=reply.rows;
        revision=reply.revision;
        if (types.SETTINGS_UPDATED) await events.emit(types.SETTINGS_UPDATED);
        return getTavernRegexes({scope:'session'});
      }
      function regexMacros(text,mode) {
        if (!mode) return text;
        return String(text).replace(/\{\{(user|char|getvar|xbgetvar|getglobalvar|var)(?:::([^{}]+))?\}\}/gi,(token,key,arg)=>{
          const kind=key.toLowerCase(),value=kind==='user'?getContext().name1:kind==='char'?currentCharacterName():
            arg?unscoped.getVariable(arg,kind==='getglobalvar'?'global':'chat'):undefined;
          if (value==null) return token;
          return mode===2?String(value).replace(/[.*+?^$()|[\]\\]/g,'\\$&'):String(value);
        });
      }
      function compileRule(row) {
        let body=row.find_regex,flags=row.tavern?'':'g';
        if (!row.native && body.startsWith('/') && body.lastIndexOf('/')>0) {
          const tail=body.lastIndexOf('/');
          flags=body.slice(tail+1);body=body.slice(1,tail);
        } else if (!row.tavern) {
          const options=body.match(/^\(\?([ims]+)\)/);
          if (options) {body=body.slice(options[0].length);flags+=options[1];}
        }
        return new RegExp(regexMacros(body,row.substituteRegex),flags);
      }
      function regexReplace(text,row,re) {
        if (!text) return text;
        const trims=(row.trimStrings || []).map(t=>regexMacros(t,1)).filter(Boolean);
        const template=String(row.replace_string??'');
        return text.replace(re,(...args)=>{
          const groups=typeof args[args.length-1]==='object'?args.pop():null;
          args.splice(-2);
          const clean=value=>trims.reduce((out,t)=>out.split(t).join(''),value || '');
          // ST expands only captures and macros. In particular, JS's special
          // dollar + quote combinations must never splice adjacent chat text
          // into a script or HTML replacement. Expand dynamic values only once.
          return template.replace(/\$(\d+)|\$<([^>]+)>|\{\{([^{}]+)\}\}/g,(token,index,name,macro)=>{
            if (macro!==undefined) return macro.toLowerCase()==='match'?clean(args[0]):regexMacros(token,1);
            if (name!==undefined) return clean(groups?.[name]);
            return clean(args[Number(index)]);
          });
        });
      }
      function formatAsTavernRegexedString(input,source='ai_output',destination='display',opts={}) {
        const where=sourceIDs[source] ?? Number(source);
        const stage=destination==='prompt'?'promptHistory':destination;
        const depth=opts?.depth;
        let text=String(input ?? '');
        const overridden=new Set();
        for (const row of regexRows()) {
          if (!row.enabled || !row.stages.includes(stage) || (opts?.isEdit && !row.run_on_edit)) continue;
          if (!(row.placement?.length ? row.placement : [1,2]).includes(where)) continue;
          if (Number.isFinite(depth) && row.min_depth!=null && row.min_depth>=0 && depth<row.min_depth) continue;
          if (Number.isFinite(depth) && row.max_depth!=null && row.max_depth>=0 && depth>row.max_depth) continue;
          try {
            const re=compileRule(row);
            if (row.native) overridden.add(re.source);
            else if (overridden.has(re.source)) continue;
            text=regexReplace(text,row,re);
          } catch (_) {report('regex','host');}
        }
        return text;
      }
      const getRegexedString=(text,placement,opts={})=>formatAsTavernRegexedString(
        text,placement,opts?.isMarkdown?'display':opts?.isPrompt?'prompt':'source',opts);
      const regexAPI={getTavernRegexes,replaceTavernRegexes,formatAsTavernRegexedString,getRegexedString};
      window.__stRegexModule={...regexAPI,regex_placement:regexPlacement,getRegexScripts:getTavernRegexes};
      const sharedAPI={...worldAPI,...regexAPI,getCharacter,getCharaFilename,getRequestHeaders,getChatCompletionModel,
        getCharacterNames:()=>characters.map(row=>row.name),getCharData:id=>copy(getCharacter(id)),
        getCurrentCharacterName:currentCharacterName,
        getLoadedPresetName,getCurrentPresetName:getLoadedPresetName,getPresetManager,getPresetNames,getPreset,replacePreset,savePreset,
        createChatMessages,deleteChatMessages,
        updatePresetWith,getTokenCountAsync,saveChat,saveChatConditional:saveChat,saveMetadata:saveWorldMetadata,saveMetadataDebounced,
        getTavernHelperVersion:()=> '0.0.0-yuejing',getCurrentChatId:()=>config.session};
      Object.assign(window,sharedAPI);
      Object.assign(helper,sharedAPI);
      if (readOnlyHistory) {
        window.setPreset=helper.setPreset=rejectRewindEdit;
        window.loadPreset=helper.loadPreset=async()=>rejectRewindEdit();
      }
      async function localRequest(path,input,init) {
        const json=(data,status=200)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json'}});
        if (String(init?.method || input?.method || 'GET').toUpperCase()!=='POST') return json({error:'method'},405);
        if (path.endsWith('/status')) return json({error:'offline',configured:!!getChatCompletionModel()},503);
        try {
          let body=init?.body;
          if (body==null && input?.clone) body=await input.clone().text();
          const data=typeof body==='string'?JSON.parse(body):body;
          if (path.endsWith('/count')) return json({token_count:estimateCount(data),estimated:true});
          if(path==='/api/settings/get'){
            if(config.manual || readOnlyHistory || !config.session || !checkpoint.revision || !hasBoundCharacterSelection())
              return json({error:'settings_unavailable'},403);
            const revision=checkpoint.revision;
            try {
              const result=await call({type:'readPluginTranscript',session:config.session,revision});
              if(result?.metadata?.revision!==revision || checkpoint.revision!==revision ||
                 result?.saved!==false || !dictionary(result.globalVariables) || !hasBoundCharacterSelection())
                return json({error:'settings_changed'},409);
              const global=storedVariables(result.globalVariables,'global');
              return new Response(JSON.stringify({settings:JSON.stringify({extension_settings:{variables:{global}}})}),
                {status:206,headers:{'Content-Type':'application/json','X-Yuejing-Scope':'global_variables_only'}});
            }catch(_){return json({error:'settings_unavailable'},403);}
          }
          if (path.startsWith('/api/chats/')) {
            const group=path==='/api/chats/group/get';
            const receipt=await verifyChatBinding(group,data);
            if(receipt)return new Response(JSON.stringify(receipt),{status:206,headers:{'Content-Type':'application/json',
              'X-Yuejing-Scope':'chat_worldbook_binding_only'}});
            if(config.manual || readOnlyHistory || !hasBoundCharacterSelection() || !checkpoint.revision ||
                !config.session || group!==!!groupId || (group?data?.id!==config.session:
                !bookAvatar || data?.file_name!==config.session || data?.avatar_url!==bookAvatar ||
                bookAvatar!==characters[chid]?.avatar))
              return json({error:'chat_scope'},403);
            const revision=checkpoint.revision;
            try {
              const result=await call({type:'readPluginTranscript',session:config.session,revision});
              const header=decodeMetadata(result?.metadata);
              if(!header || header.revision!==revision || revision!==checkpoint.revision || result?.saved!==false ||
                 !hasBoundCharacterSelection())return json({error:'chat_changed'},409);
              const rows=JSON.parse(result.chatJSON);
              if(!Array.isArray(rows))return json({error:'chat_read_failed'},409);
              const details=header.data;
              if(dictionary(result.variables))details.variables=storedVariables(result.variables,'chat');
              if(boundChatBook)details[METADATA_KEY]=boundChatBook;
              return new Response(JSON.stringify([{chat_metadata:details},...rows]),{status:200,
                headers:{'Content-Type':'application/json','X-Yuejing-Scope':'active_speaker_projection'}});
            } catch (_) {return json({error:'chat_read_unavailable'},403);}
          }
          if (!data?.name || typeof data.name!=='string') return json({error:'name'},400);
          if (path.endsWith('/get')) {
            const book=await loadWorldInfo(data.name);
            return book?json(book):json({error:'book_not_available'},404);
          }
          await saveWorldInfo(data.name,data.data);
          return json({ok:true});
        } catch (_) {return json({error:'invalid_or_read_only'},400);}
      }
      const packages=items.filter(item=>item.bundleRoot && item.digest);
      // new Request('/...') and new URL('/...', location.href) expose the
      // package page's absolute origin. Only its exact local authority is an
      // alias for a relative request. Bundle and external hosts stay distinct.
      const packagePage=window.location?.protocol==='yuejing-st:' && window.location.host==='localhost';
      const residentAddress=value=>packagePage
        ? String(value||'').replace(/^yuejing-st:\/\/localhost(?=\/)/i,'') : String(value||'');
      // Only a local ST plugin path is a candidate for a service grant. The
      // user's server origin and the server's CSRF token stay in native code.
      function servicePath(address) {
        const raw=residentAddress(address);
        const local=raw.replace(/^https:\/\/localhost(?::443)?(?=\/)/i,'').replace(/^\.\//,'/');
        const pattern=/^\/?api\/plugins(?:\/|[?#]|$)/i;
        if (pattern.test(local)) return local.startsWith('api/')?'/'+local:local;
        // Foreign plugin URLs and paths normalized from traversal must not
        // fall through to a different transport, even with networking enabled.
        if (/(?:^|\/)api\/plugins(?:\/|[?#]|$)/i.test(raw.split(/[?#]/)[0])) return '';
        try {
          if (pattern.test(new URL(raw,'https://localhost/').pathname)) return '';
        } catch (_) {}
        return null;
      }
      // Upstream callers commonly set pathname on new URL(getApiUrl()).
      // Only the probed origin may use Extras. Absolute requests for that
      // origin also pass through consent when made with ordinary fetch.
      function extrasPath(address,forced=false) {
        const raw=String(address||'');
        const discovery=/^(?:(?:https?:)?\/\/[^/]+)?\/?api\/modules$/i.test(raw.split(/[?#]/)[0]);
        const restricted=forced || discovery;
        if (!extras) return restricted?'':null;
        const absolute=/^(?:https?:)?\/\//i.test(raw);
        if (!absolute && !restricted) return null;
        if (!absolute && !/^\/?api\//.test(raw)) return '';
        try {
          const url=new URL(raw,extras.origin+'/');
          if (url.origin!==extras.origin) return restricted?'':null;
          const head=raw.split(/[?#]/)[0];
          if (url.username || url.password || url.hash || raw.includes('#') || /[\\\s]/.test(head) ||
              head.includes('@') || head.includes('%') || /\/\.\.?(?:\/|$)/.test(head) || !url.pathname.startsWith('/api/')) return '';
          return url.pathname+url.search;
        } catch (_) {return restricted?'':null;}
      }
      async function doExtrasFetch(endpoint,args={}) {
        return requestService(endpoint,args||{},true);
      }
      function requestService(input,init={},extrasOnly=false) {
        const address=residentAddress(typeof input==='string'?input:input?.url || input?.href);
        const extrasRoute=extrasPath(address,extrasOnly);
        const path=extrasRoute ?? servicePath(address);
        const local=address.replace(/^https?:\/\/localhost(?=\/)/i,'').replace(/^\.\//,'/');
        const route='/'+local.split(/[?#]/)[0].replace(/^\//,'');
        if (path===null) {
          if (['/api/worldinfo/get','/api/worldinfo/edit','/api/chats/get','/api/chats/group/get',
               '/api/tokenizers/openai/count','/api/backends/chat-completions/status','/api/settings/get'].includes(route))
            return localRequest(route,input,init);
          return null;
        }
        return (async()=>{
          const method=String(init?.method || input?.method || 'GET').toUpperCase();
          const signal=init?.signal || input?.signal;
          if (signal?.aborted) throw new DOMException('Aborted','AbortError');
          if (!path) return new Response(extrasOnly&&!extras?'{"error":"disabled"}':'{"error":"forbidden"}',
            {status:403,headers:{'Content-Type':'application/json'}});
          let body=init?.body;
          if (body==null && input?.clone && input.body!=null) body=await input.clone().text();
          if (body!=null && typeof body!=='string') body='[unsupported payload]';
          if (signal?.aborted) throw new DOMException('Aborted','AbortError');
          // Deliberately drop all caller headers and transport options.
          const frame={type:'serviceFetch',method,path,body:body??null};
          if (extrasRoute!==null) frame.extrasID=extras.id;
          const reply=await call(frame,undefined,signal);
          if (signal?.aborted) throw new DOMException('Aborted','AbortError');
          if (!reply || reply.failure) {
            const failure=reply?.failure || 'failed';
            const status=['failed','csrf','redirected'].includes(failure)?502:403;
            return new Response(JSON.stringify({error:failure}),{status,headers:{'Content-Type':'application/json'}});
          }
          const data=[204,205,304].includes(reply.status)?null:Uint8Array.from(atob(reply.data),ch=>ch.charCodeAt(0));
          return new Response(data,{status:reply.status,headers:{'Content-Type':reply.mime}});
        })();
      }
      window.__yjServiceFetch=requestService;
      if (!window.__stOrigFetch) {
        const fallback=window.fetch?.bind(window);
        window.fetch=(input,init)=>requestService(input,init) || (fallback?fallback(input,init):Promise.reject(new Error('No transport')));
      }
      // The resident page uses fetch for all bridged XHR. On a manual page,
      // leave unrelated native XHR intact, including its event listeners.
      const NativeXHR=window.__stOrigFetch?null:window.XMLHttpRequest;
      window.XMLHttpRequest=function() {
        const xhr=NativeXHR?new NativeXHR():{};
        const nativeOpen=xhr.open;
        const listeners=new Map();
        let transport=null, shadow=[];
        if (!NativeXHR) {
          Object.assign(xhr,{readyState:0,status:0,statusText:'',responseText:'',response:'',responseType:''});
          xhr.addEventListener=(name,fn)=>{if(!listeners.has(name))listeners.set(name,new Set());listeners.get(name).add(fn);};
          xhr.removeEventListener=(name,fn)=>listeners.get(name)?.delete(fn);
        }
        function notify(name) {
          const event=new Event(name);
          if (NativeXHR) xhr.dispatchEvent(event);
          else {
            xhr['on'+name]?.call(xhr,event);
            for(const fn of listeners.get(name)||[])fn.call(xhr,event);
          }
        }
        xhr.open=function(method,url,async=true,user,password) {
          transport?.abort();
          for (const key of shadow) delete xhr[key];
          shadow=[];
          const path=extrasPath(url) ?? servicePath(url);
          if (path===null && nativeOpen) return nativeOpen.apply(xhr,arguments);
          if (async===false) throw new DOMException('Asynchronous confirmation required','InvalidAccessError');
          if (path!==null && (user!=null || password!=null)) throw new DOMException('Credentials not accepted','SecurityError');
          const verb=String(method||'GET').toUpperCase(),headers=Object.create(null);
          const signal=(transport=new AbortController()).signal;
          let sent=false, replyHeaders=null;
          const properties={
            readyState:1,status:0,statusText:'',responseText:'',response:'',responseType:'',responseURL:'',
            setRequestHeader:(key,value)=>{headers[String(key)]=String(value);},
            getResponseHeader:key=>replyHeaders?.get(key)??null,
            getAllResponseHeaders:()=>replyHeaders?Array.from(replyHeaders.entries(),([k,v])=>k+': '+v+'\r\n').join(''):'',
            abort(){
              if(signal.aborted||xhr.readyState===4)return;
              transport.abort();xhr.readyState=0;notify('abort');notify('loadend');
            },
            send(body){
              if(sent||signal.aborted)throw new DOMException('Already sent','InvalidStateError');
              sent=true;
              window.fetch(String(url),{method:verb,headers,signal,body:['GET','HEAD'].includes(verb)?undefined:body})
                .then(async res=>{
                  const text=await res.text();
                  if(signal.aborted)return;
                  replyHeaders=res.headers;xhr.status=res.status;xhr.statusText=res.statusText||'';
                  xhr.responseURL=res.url||'';xhr.responseText=text;xhr.response=text;
                  if(xhr.responseType==='json'){try{xhr.response=JSON.parse(text);}catch(_){xhr.response=null;}}
                  xhr.readyState=4;notify('readystatechange');notify('load');notify('loadend');
                }).catch(()=>{
                  if(signal.aborted)return;
                  xhr.readyState=4;notify('readystatechange');notify('error');notify('loadend');
                });
            }
          };
          shadow=Object.keys(properties);
          for(const key of shadow)Object.defineProperty(xhr,key,{configurable:true,writable:true,value:properties[key]});
          notify('readystatechange');
        };
        return xhr;
      };
      Object.assign(window.XMLHttpRequest,{UNSENT:0,OPENED:1,HEADERS_RECEIVED:2,LOADING:3,DONE:4});
      if(NativeXHR)window.XMLHttpRequest.prototype=NativeXHR.prototype;
      const filePath=(item,relative)=>[item.manifestRoot,relative].filter(Boolean).join('/');
      function packageByName(name) {
        const key=extensionName(name);
        if (!key) return null;
        const folders=packages.filter(item=>extensionName(item.folder)===key);
        const candidates=folders.length?folders:packages.filter(item=>aliases(item).includes(key));
        return candidates.length===1?candidates[0]:null;
      }
      const mounts=packages.flatMap(item=>{
        try {
          const root=decodeURIComponent(item.bundleRoot);
          // A module can return just URL.pathname to a host helper, or a
          // Request can first resolve it against the resident page origin.
          const path=root.startsWith('yuejing-st://bundle/'+item.digest+'/')
            ? root.slice('yuejing-st://bundle'.length):null;
          return [{item,root,path}];
        } catch (_) {return [];}
      });
      const assetHead=address=>residentAddress(address).split(/[?#]/)[0]
        .replace(/^(?:https:\/\/localhost(?::443)?|http:\/\/localhost(?::80)?)(?=\/)/i,'')
        .replace(/^(?:\.\/)+/,'');
      function assetNamespace(address) {
        const path=assetHead(address);
        // Retired pages can leave behind a package URL. A stale SHA-256
        // mount belongs to the local namespace even after it disappears.
        return /^(?:yuejing-st:|\/?scripts\/extensions\/|\/[a-f0-9]{64}\/)/i.test(path) ||
          mounts.some(({item})=>path.startsWith('/'+item.digest+'/'));
      }
      function assetRoute(address) {
        const plain=assetHead(address);
        if (!plain || plain.includes('\\') || /%(?:2f|5c|00)/i.test(plain)) return null;
        let path;
        try {path=decodeURIComponent(plain);} catch(_){return null;}
        if (path.includes('\0') || path.split('/').includes('..')) return null;
        for (const mount of mounts) {
          const prefix=path.startsWith(mount.root)?mount.root:mount.path;
          if (prefix && path.startsWith(prefix)) return [mount.item,path.slice(prefix.length)];
        }
        const ext=path.match(/^\/?scripts\/extensions\/(?:third-party\/)?([^/]+)\/(.+)$/);
        if (ext) {
          const item=packageByName(ext[1]);
          return item ? [item,filePath(item,ext[2])] : null;
        }
        if (path.startsWith('/') || path.includes(':')) return null;
        const matches=packages.filter(item=>(item.paths || []).includes(filePath(item,path)));
        return matches.length===1 ? [matches[0],filePath(matches[0],path)] : null;
      }
      // A yuejing-st://bundle module and the localhost page have different origins.
      // Keep authored entry and import paths in the package, and give WebKit
      // a same-origin Blob for each source actually requested by a Worker.
      const workerPackages=new Set(),workerURLs=new Map();
      function discardWorkerURLs(item) {
        const urls=workerURLs.get(item);
        if (urls) for (const url of urls.values()) URL.revokeObjectURL(url);
        workerURLs.delete(item);
        workerPackages.delete(item);
      }
      function workerURL(item,path,stack=new Set()) {
        if (!workerURLs.has(item)) workerURLs.set(item,new Map());
        const urls=workerURLs.get(item);
        if (urls.has(path)) return urls.get(path);
        if (stack.has(path) || !Object.hasOwn(item.workerSources || {},path))
          throw new DOMException('Worker module unavailable','NetworkError');
        stack.add(path);
        let source=item.workerSources[path];
        const links=item.workerImports?.[path] || [];
        let limit=source.length;
        for (let i=links.length-1;i>=0;i--) {
          const edge=links[i], end=edge.start+edge.length;
          if (!Number.isInteger(edge.start) || !Number.isInteger(edge.length) || edge.start<0 ||
              edge.length<=0 || end>limit) throw new DOMException('Invalid module reference','NetworkError');
          source=source.slice(0,edge.start)+workerURL(item,edge.path,stack)+source.slice(end);
          limit=edge.start;
        }
        stack.delete(path);
        const type=path.endsWith('.json')?'application/json':'text/javascript';
        const url=URL.createObjectURL(new Blob([source],{type}));
        urls.set(path,url);
        return url;
      }
      if (packages.some(item=>item.workerPaths?.length)) {
        // Bare new Worker("./path.js") has no import.meta.url at runtime.
        // Resolve only a literal recorded by the installer. Two different
        // module directories may legitimately declare the same relative name.
        function workerRoute(address) {
          const key=String(address||'').split(/[?#]/)[0];
          const matches=mounts.flatMap(({item})=>own(item.workerAliases,key)
            ? item.workerAliases[key].map(path=>[item,path]):[]);
          if (matches.length>1) throw new DOMException('Ambiguous worker entry','NetworkError');
          const route=matches[0] || assetRoute(address);
          if (!route && assetNamespace(address)) throw new DOMException('Unknown worker package','NetworkError');
          return route;
        }
        for (const kind of ['Worker','SharedWorker']) {
          const Constructor=window[kind];
          if (typeof Constructor!=='function') continue;
          const proxy=new Proxy(Constructor,{construct(target,args,newTarget){
            const route=workerRoute(args[0]);
            if (!route) return Reflect.construct(target,args,newTarget);
            const [item,path]=route;
            try {
              if (!workerPackages.has(item) || !item.workerPaths?.includes(path))
                throw new DOMException('Unknown worker entry','NetworkError');
              const worker=Reflect.construct(target,[workerURL(item,path),...args.slice(1)],newTarget===proxy?target:newTarget);
              worker.addEventListener?.('error',()=>report('worker',item.id),{once:true});
              return worker;
            } catch (error) { report('worker',item.id);throw error; }
          }});
          window[kind]=proxy;
        }
        window.addEventListener?.('pagehide',event=>{
          if (!event.persisted) for (const item of workerPackages) discardWorkerURLs(item);
        });
      }
      function withAssetURL(response,url) {
        // Synthetic Responses otherwise have an empty URL. Bundlers resolve
        // lazy resources relative to the final manifest URL, even on a clone.
        const clone=response.clone;
        Object.defineProperties(response,{
          url:{value:url,configurable:true},
          clone:{value:function(){return withAssetURL(clone.call(this),url);},configurable:true,writable:true}
        });
        return response;
      }
      window.__yjAssetResponse=(url,method='GET')=>{
        const route=assetRoute(url);
        if (!route) return assetNamespace(url)?Promise.resolve(new Response('',{status:404})):null;
        if (!['GET','HEAD'].includes(String(method).toUpperCase())) return Promise.resolve(new Response('',{status:405}));
        const [item,path]=route;
        const search=String(url).split('#')[0].match(/\?.*$/)?.[0]||'';
        const target=item.bundleRoot+path.split('/').map(encodeURIComponent).join('/')+search;
        return call({type:'readPluginAsset',digest:item.digest,path}).then(asset=>{
          if (!asset) {report('asset',item.id);return withAssetURL(new Response('',{status:404}),target);}
          const data=String(method).toUpperCase()==='HEAD'?null:Uint8Array.from(atob(asset.data),c=>c.charCodeAt(0));
          return withAssetURL(new Response(data,{status:200,headers:{'Content-Type':asset.mime}}),target);
        });
      };
      const htmlEscape=v=>String(v??'').replace(/[&<>"']/g,ch=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]));
      function simpleTemplate(source,data) {
        const lookup=path=>String(path).split('.').reduce((obj,key)=>key==='this'?obj:own(obj,key)?obj[key]:undefined,data);
        return source.replace(/\{\{#(if|unless|each)\s+([\w.]+)\s*\}\}([\s\S]*?)\{\{\/\1\}\}/g,(_,kind,key,body)=>{
          const value=lookup(key), [yes,no='']=body.split('{{else}}');
          if (kind==='each') return Array.isArray(value)?value.map(v=>simpleTemplate(yes,v)).join(''):no;
          return (kind==='if'?!!value:!value)?yes:no;
        }).replace(/\{\{\{\s*([\w.]+)\s*\}\}\}|\{\{\s*([\w.]+)\s*\}\}/g,
          (_,raw,safe)=>raw?String(lookup(raw)??''):htmlEscape(lookup(safe)));
      }
      function renderExtensionTemplate(name,template,data={}) {
        const item=packageByName(name);
        const path=String(template||'').replace(/^\.\//,'');
        const key=item && [path,path+'.html',path+'.hbs',path+'.handlebars'].map(p=>filePath(item,p))
          .find(p=>own(item.templates,p));
        if (!key) {report('asset',item?.id);throw new Error('Missing extension template');}
        const source=item.templates[key].replace(/\b(src|href|poster)=(["'])([^"']+)\2/gi,(match,field,q,relative)=>{
          if (/^(?:[a-z]+:|\/|#|\{)/i.test(relative)) return match;
          const url=new URL(relative,item.bundleRoot+key);
          return url.href.startsWith(item.bundleRoot)?field+'='+q+url.href+q:match;
        });
        return window.Handlebars?.compile ? window.Handlebars.compile(source)(data) : simpleTemplate(source,data);
      }
      const templateAPI={renderExtensionTemplate,renderExtensionTemplateAsync:async (...args)=>renderExtensionTemplate(...args)};
      Object.assign(window,templateAPI);
      if (window.jQuery) {
        const $=window.jQuery, originalAjax=$.ajax;
        $.ajax=(url,opts={})=>{
          const o=typeof url==='string'?{...opts,url}:url||{};
          const service=(extrasPath(o.url) ?? servicePath(o.url))!==null;
          if (!service && !assetRoute(o.url)) return originalAjax.call($,o);
          const method=String(o.method||o.type||'GET').toUpperCase();
          let target=String(o.url),body;
          if(o.data!=null && (method==='GET'||method==='HEAD')) {
            if(typeof o.data!=='string' && Object.values(o.data).some(value=>value!=null && typeof value==='object')){
              const error=new TypeError('Unsupported query data');o.error?.(error);return Promise.reject(error);
            }
            const query=typeof o.data==='string'?o.data:new URLSearchParams(o.data).toString();
            if(query)target+=(target.includes('?')?'&':'?')+query;
          } else if(o.data!=null)body=typeof o.data==='string'?o.data:JSON.stringify(o.data);
          return window.fetch(target,{method,body,signal:o.signal}).then(async response=>{
            if (!response.ok) throw new Error(service?'Plugin service request denied or failed':'Missing extension asset');
            const value=o.dataType==='json'?await response.json():await response.text();
            o.success?.(value);return value;
          }).catch(err=>{o.error?.(err);throw err;});
        };
        function shorthand(method,url,data,success,dataType) {
          if(typeof data==='function'){dataType=dataType||success;success=data;data=undefined;}
          return $.ajax({url,method,data,success,dataType});
        }
        $.get=(url,data,success,type)=>shorthand('GET',url,data,success,type);
        $.post=(url,data,success,type)=>shorthand('POST',url,data,success,type);
        $.getJSON=(url,data,success)=>shorthand('GET',url,data,success,'json');
      }
      function activeOrder(settings,character) {
        const groups=Array.isArray(settings.prompt_order)?settings.prompt_order:[];
        const match=groups.find(row=>row?.character_id!=null && String(row.character_id)===String(character?.id))
          ?? groups.find(row=>String(row?.character_id)==='100001') ?? groups.find(row=>row?.character_id==null);
        return Array.isArray(match?.order)?match.order:[];
      }
      function promptCollection(generationType) {
        if (generationType!==undefined) {
          const type=String(generationType || 'normal').trim().toLowerCase();
          const source=this.serviceSettings;
          const ordered=this.getPromptOrderForCharacter(this.activeCharacter);
          const stored=new Map((source?.prompts || []).map(row=>[row.identifier,row]));
          const output=new PromptCollection();
          for(const entry of ordered) {
            const row=stored.get(entry.identifier);
            if(!row)continue;
            if((entry.enabled ?? row.enabled ?? true) && !row.disabled &&
               (!row.injection_trigger?.length || row.injection_trigger.includes(type)))
              output.add(this.preparePrompt(row));
            else if(entry.identifier==='main')output.add(this.preparePrompt({...row,content:''}));
          }
          return output;
        }
        const settings=window.__stOpenAIModule?.oai_settings || window.oai_settings || getContext().chatCompletionSettings || {};
        const prompts=settings.prompts || [], order=activeOrder(settings,promptFacade.activeCharacter);
        const index=new Map(prompts.map(p=>[p.identifier,p]));
        const visible=[];
        function add(prompt,position) {
          if (!prompt) return;
          const row=new Proxy(prompt,{
            get(target,key) {
              if (key==='enabled') return position?.enabled ?? target.enabled ?? true;
              if (key==='id') return target.id ?? target.identifier;
              return target[key];
            },
            set(target,key,value) {
              if (readOnlyHistory && (key==='enabled' ? (position?.enabled ?? target.enabled ?? true) : target[key])!==value)
                rejectRewindEdit();
              if (key==='enabled' && position) position.enabled=!!value;
              return Reflect.set(target,key,value);
            }
          });
          visible.push(row);
          index.delete(prompt.identifier);
        }
        for (const entry of order) add(index.get(entry.identifier),entry);
        for (const prompt of index.values()) add(prompt,null);
        return new PromptCollection(...visible);
      }
      let rendering=false,savePending=null;
      const promptFacade={
        activeCharacter:characters[chid]?{id:chid,name:characters[chid].name}:null,
        get serviceSettings(){return readOnlyHistory?copy(chatSettings()):chatSettings();},
        getPromptOrderForCharacter(character){return activeOrder(this.serviceSettings,character || this.activeCharacter);},
        getPromptCollection:promptCollection,
        isPromptDisabledForActiveCharacter(identifier) {
          const item=this.getPromptOrderForCharacter(this.activeCharacter).find(row=>row.identifier===identifier);
          return item?.enabled===false;
        },
        preparePrompt(prompt,original=null) {
          const live=getContext();
          const vars={user:live.name1,char:currentCharacterName(),persona:powerUser.persona_description,original};
          const content=String(prompt?.content ?? '').replace(/\{\{(user|char|persona|original)\}\}/gi,
            (token,key)=>vars[key.toLowerCase()] ?? token);
          return {...prompt,content};
        },
        async tryGenerate() {return Generate('quiet',{},true);},
        setChatCompletion(completion) {
          this.messages=copy(completion.getMessages());
          this.overriddenPrompts=[...(completion.getOverriddenPrompts?.() ?? [])];
          this.estimatedTokens=this.messages.reduce((sum,message)=>sum+estimateCount(message),0);
        },
        async render() {
          const next=promptCollection();
          for (const row of next.collection) row.enabled=row.enabled;
          if (!rendering && types.SETTINGS_UPDATED) {
            rendering=true;
            try {await events.emit(types.SETTINGS_UPDATED);} finally {rendering=false;}
          }
          return next;
        }
      };
      function installPanelAPI() {
        // Installed extensions run first. Do not shadow a provider which
        // already supplies its own job tracking, frame layout or prompt UI.
        window.xiaobaixStreamingGeneration ??= sharedStatus;
        window.xiaobaix ??= {};
        if (Object.isExtensible(window.xiaobaix)) window.xiaobaix.refreshIframeHeights ??= ()=>{
          for (const frame of frames.values()) {
            try {if (frame.active()) frame.resize(null,true);} catch (_) {}
          }
          post({type:'refreshIframeHeights'});
        };
        const st=window.SillyTavern;
        const manager=window.promptManager || st.promptManager || getContext().promptManager ||
          window.__stOpenAIModule?.promptManager || promptFacade;
        window.promptManager ??= manager;
        st.promptManager ??= manager;
        if (window.__stOpenAIModule) window.__stOpenAIModule.promptManager ??= manager;
        if (window.__stScriptModule) window.__stScriptModule.promptManager ??= manager;
      }
      function installSettingsAPI() {
        const st=window.SillyTavern;
        st.extensionSettings ??= settings;
        st.saveMetadataDebounced ??= saveMetadataDebounced;
        st.saveSettings ??= ()=>{
          saveVariableView('global');
          const live=getContext();
          return live.saveSettings?.();
        };
        st.saveSettingsDebounced ??= ()=>{
          if (!savePending) savePending=Promise.resolve().then(()=>{
            savePending=null;
            saveVariableView('global');
            const live=getContext();
            return (live.saveSettingsDebounced || live.saveSettings)?.call(live);
          });
          return savePending;
        };
        window.saveSettingsDebounced ??= st.saveSettingsDebounced;
        window.chat_metadata ??= metadata;
        window.power_user ??= powerUser;
        window.__yjExtensionPreferences=()=>{
          const data={...settings,variables:{...settings.variables}};
          delete data.apiUrl;
          delete data.apiKey;
          delete data.variables.global;
          if (!Object.keys(data.variables).length) delete data.variables;
          return data;
        };
      }
      // Keep module imports and getContext on the same page-owned values.
      // In particular a variable write must be visible to both APIs before
      // the next microtask without replacing an unrelated global key.
      const usableKey=key=>typeof key==='string' && key.length && !['__proto__','prototype','constructor'].includes(key);
      const fieldName=(name,args)=>String(args?.key ?? name ?? '');
      function typedVariable(type,name,args) {
        const prop=fieldName(name,args);
        if (!usableKey(prop)) return '';
        const all=unscoped.getVariables({type});
        let value=own(all,prop)?all[prop]:undefined;
        if(args?.index!==undefined) {
          const index=String(args.index);
          if(!usableKey(index)) return '';
          try {
            const parsed=typeof value==='string'?JSON.parse(value):value;
            value=own(parsed,index)?parsed[index]:undefined;
          } catch (_) {}
        }
        if(typeof value==='object' && value!==null)return stringify(value);
        if(value==null || value==='')return '';
        return String(value).trim()!=='' && Number.isFinite(Number(value)) ? Number(value) : value;
      }
      function setTypedVariable(type,name,value,args) {
        const key=String(name??'');
        if(!usableKey(key))throw new Error('Expected a variable name');
        const all=copy(unscoped.getVariables({type}));
        if(args?.index===undefined)all[key]=value;
        else {
          const index=String(args.index);
          if(!usableKey(index))throw new Error('Invalid index');
          let owner=all[key];
          if(typeof owner==='string' && owner!=='')owner=JSON.parse(owner);
          const number=/^(?:0|[1-9]\d*)$/.test(index);
          if(owner==null || owner==='')owner=number?[]:{};
          if(!owner || typeof owner!=='object' || (Array.isArray(owner) && !number))throw new Error('Invalid collection');
          if(args.as==='number' && !Number.isFinite(Number(value)))throw new Error('Invalid number');
          if(Array.isArray(owner) && Number(index)>owner.length)throw new Error('Index beyond current list');
          owner[index]=args.as==='number'?Number(value):args.as==='boolean'?/^(?:true|1|yes|on)$/i.test(value):
            args.as==='string'?String(value):value;
          all[key]=JSON.stringify(owner);
        }
        unscoped.replaceVariables(all,{type});
        return value;
      }
      const variableModule={
        getLocalVariable:(name,args)=>typedVariable('chat',name,args),
        setLocalVariable:(name,value,args)=>setTypedVariable('chat',name,value,args),
        getGlobalVariable:(name,args)=>typedVariable('global',name,args),
        setGlobalVariable:(name,value,args)=>setTypedVariable('global',name,value,args)
      };
      const accountState=()=>dictionary(settings.accountStorage)?settings.accountStorage:{};
      const accountStorage={
        getItem(key){const state=accountState();return own(state,key)?String(state[key]):null;},
        setItem(key,value){
          if(!usableKey(String(key)))throw new Error('Invalid storage key');
          if(this.getItem(key)===String(value))return;
          settings.accountStorage={...accountState(),[key]:String(value)};
          window.SillyTavern.saveSettingsDebounced();
        },
        removeItem(key){
          if(!own(accountState(),key))return;
          delete settings.accountStorage[key];
          window.SillyTavern.saveSettingsDebounced();
        },
        getState:()=>copy(accountState())
      };
      const promptTypes={NONE:-1,IN_PROMPT:0,IN_CHAT:1,BEFORE_PROMPT:2};
      const promptRoles={SYSTEM:0,USER:1,ASSISTANT:2};
      const personaPositions={IN_PROMPT:0,AFTER_CHAR:1,TOP_AN:2,BOTTOM_AN:3,AT_DEPTH:4};
      const promptPositions={RELATIVE:0,ABSOLUTE:1};
      class PromptCollection {
        constructor(...rows){this.overriddenPrompts=[];this.collection=[];this.add(...rows);}
        add(...rows){this.collection.push(...rows);}
        set(row,index){this.collection[index]=row;}
        get(id){return this.collection.find(row=>row?.identifier===id);}
        index(id){return this.collection.findIndex(row=>row?.identifier===id);}
        has(id){return this.index(id)>=0;}
        override(row,index){this.set(row,index);this.overriddenPrompts.push(row.identifier);}
      }
      const extensionTypes=Object.fromEntries(items.filter(row=>row.manifest && row.folder)
        .map(row=>['third-party/'+row.folder,'local']));
      const tagMap=Object.fromEntries(characters.filter(c=>c.avatar).map(c=>[c.avatar,(c.tags||[]).slice()]));
      const getTagKeyForEntity=value=>{
        if(value===groupId && groupId)return groupId;
        if(value?.avatar && own(tagMap,value.avatar))return value.avatar;
        return getCharacter(value?.id??value)?.avatar;
      };
      const findChar=({name=null,allowAvatar=true,insensitive=true,filteredByTags=null,preferCurrentChar=true}={})=>{
        const matches=c=>(!name || (allowAvatar && name===c.avatar) ||
          (insensitive ? String(c.name).localeCompare(String(name),undefined,{sensitivity:'base'})===0 : c.name===name)) &&
          (!filteredByTags || filteredByTags.every(t=>c.tags?.includes(t)));
        const current=selectedCharacter();
        return preferCurrentChar && current && matches(current) ? current : characters.find(matches);
      };
      const messageTime=value=>new Date(value??Date.now()).toISOString();
      // An extension cannot query the persona library. The native panel
      // supplies a one-page selection, with no stable IDs or actual files.
      types.PERSONA_CHANGED='persona_changed';
      let personaGrant=null;
      const currentUserAvatar=()=>personaGrant?.active || '';
      const currentUserName=()=>personaGrant?.committed?.name ?? getContext().name1;
      function receiveSharedPersonas(projection) {
        personaGrant=null;
        powerUser.personas=Object.create(null);
        powerUser.persona_descriptions=Object.create(null);
        if (!config.manual && config.session && !readOnlyHistory && projection?.grant && Array.isArray(projection.users)) {
          const users=new Map();
          for (const row of projection.users) {
            if (typeof row?.avatar!=='string' || !row.avatar || typeof row.name!=='string' ||
                typeof row.description!=='string') continue;
            users.set(row.avatar,{name:row.name,description:row.description});
          }
          if (users.has(projection.active)) {
            personaGrant={id:projection.grant,active:projection.active,users,busy:false};
            for (const [avatar,user] of users) {
              powerUser.personas[avatar]=user.name;
              powerUser.persona_descriptions[avatar]={description:user.description};
            }
          }
        }
        refreshHostBindings('user_avatar','name1');
        return personaGrant?.id ?? null;
      }
      const getUserAvatars=async()=>personaGrant?[...personaGrant.users.keys()]:[];
      async function setUserAvatar(avatar) {
        const grant=personaGrant, user=grant?.users.get(avatar);
        if (!user || readOnlyHistory) throw new Error('Share the persona from the current panel first');
        if (grant.busy) throw new Error('A persona change is already being reviewed');
        if (avatar===grant.active) return;
        grant.busy=true;
        try {
          const result=await call({type:'switchSharedPersona',grant:grant.id,avatar});
          if (grant!==personaGrant || result?.grant!==grant.id || result?.avatar!==avatar)
            throw new Error('The shared personas changed');
          grant.active=avatar;
          grant.committed=user;
          powerUser.persona_description=user.description;
          refreshHostBindings('user_avatar','name1');
          await events.emit(types.PERSONA_CHANGED,avatar);
        } finally {grant.busy=false;}
      }
      const getCurrentUserHandle=()=>ctx.userHandle || 'default-user';
      // The plugin already owns these bytes. The only native receipt is for
      // the approved gallery copy. Do not exchange storage paths or names.
      // Some extensions include the entire returned address in a toast.
      // Strip inline image bytes before that text reaches the native UI.
      if (window.toastr) for (const kind of ['info','success','warning','error']) {
        const notify=window.toastr[kind];
        if (typeof notify!=='function') continue;
        window.toastr[kind]=function(message,...rest) {
          const text=typeof message!=='string'?message:
            message.replace(/data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+/gi,'[图片数据已省略]');
          return notify.call(this,text,...rest);
        };
      }
      async function saveBase64AsFile(base64Data,subFolder,fileName,extension) {
        if (readOnlyHistory) rejectRewindEdit();
        if (!config.session || typeof base64Data!=='string' || typeof extension!=='string')
          throw new Error('A current chat and a base64 image are required');
        const normalized=extension.trim().toLowerCase(),format=normalized==='jpg'?'jpeg':normalized;
        if (!['png','jpeg','webp','gif'].includes(format)) throw new Error('Unsupported gallery image format');
        const mime='image/'+format;
        let base64=base64Data.trim();
        if (/^data:/i.test(base64)) {
          const comma=base64.indexOf(',');
          if (comma<0 || base64.slice(0,comma).toLowerCase()!=='data:'+mime+';base64')
            throw new Error('Mismatched gallery image format');
          base64=base64.slice(comma+1);
        }
        base64=base64.replace(/[\r\n\t ]/g,'');
        if (!base64 || base64.length%4 || !/^[A-Za-z0-9+/]+={0,2}$/.test(base64))
          throw new Error('Invalid base64 image');
        const reply=await call({type:'saveBase64AsFile',session:config.session,format,base64});
        if (reply?.saved!==true || reply.mime!==mime) throw new Error('No local image receipt');
        return 'data:'+mime+';base64,'+base64;
      }
      function safeDownload(content,fileName,contentType) {
        const blob=content instanceof Blob ? content : new Blob([content],{type:contentType || 'application/octet-stream'});
        const link=document.createElement('a'), address=URL.createObjectURL(blob);
        link.href=address;
        link.download=String(fileName||'download');
        link.hidden=true;
        try {document.body.appendChild(link);link.click();}
        finally {link.remove();setTimeout(()=>URL.revokeObjectURL(address),0);}
      }
      const scriptTypes=Object.freeze({GLOBAL:0,PRESET:2,SCOPED:1});
      const regexScope=kind=>kind===scriptTypes.SCOPED?'character':kind===scriptTypes.PRESET?'preset':
        kind===scriptTypes.GLOBAL?'global':null;
      const validRegexAccess=(meta,rows)=>!!bookAvatar && meta?.avatar===bookAvatar &&
        typeof meta.revision==='string' && !!meta.revision && Array.isArray(meta.ids) &&
        Array.isArray(meta.hasRunOnEdit) && meta.hasRunOnEdit.length===meta.ids.length &&
        Array.isArray(rows) && rows.length>=meta.ids.length && rows.every(r=>r?.scope==='character');
      let regexAccess=validRegexAccess(config.catalog?.cardRegexAccess,characterRegexes)?
        copy(config.catalog.cardRegexAccess):null, savingScoped=false;
      // Native rules of the projected speaker are already available. This
      // compatibility check can never grant script permission to another card.
      function isScopedScriptsAllowed(character) {
        return hasBoundCharacterSelection() && !!regexAccess && character?.avatar===bookAvatar && cardOwner?.avatar===bookAvatar;
      }
      function allowScopedScripts(character) {
        if (!character?.avatar) return;
        if (!isScopedScriptsAllowed(character)) throw new Error('Only the current character is available');
      }
      function engineScript(row,index,access) {
        const script={id:access?.ids[index]??row.id,scriptName:row.script_name,findRegex:row.find_regex,
          replaceString:row.replace_string,placement:[...(row.placement || [])],disabled:!row.enabled,
          trimStrings:[...(row.trimStrings || [])],substituteRegex:row.substituteRegex??0,
          markdownOnly:row.stages.includes('display'),promptOnly:row.stages.includes('promptHistory'),
          minDepth:row.min_depth??null,maxDepth:row.max_depth??null};
        if (!access || access.hasRunOnEdit[index]) script.runOnEdit=!!row.run_on_edit;
        return script;
      }
      function getScriptsByType(kind,opts={}) {
        const scope=regexScope(kind);
        if (!scope) return [];
        const scoped=kind===scriptTypes.SCOPED;
        if (scoped && (!hasBoundCharacterSelection() || (opts?.allowedOnly && !isScopedScriptsAllowed(cardOwner)))) return [];
        const access=scoped?regexAccess:null;
        const rows=access?characterRegexes.slice(0,access.ids.length):regexRows().filter(r=>r.scope===scope);
        return rows.map((row,i)=>engineScript(row,i,access));
      }
      function getRegexScripts(opts={}) {
        if (typeof opts==='string' || opts?.scope) return getTavernRegexes(opts);
        return Object.values(scriptTypes).flatMap(kind=>getScriptsByType(kind,opts));
      }
      function publishScopedCopy() {
        if (isScopedScriptsAllowed(cardOwner)) cardOwner.data.extensions.regex_scripts=getScriptsByType(scriptTypes.SCOPED);
      }
      publishScopedCopy();
      async function saveScriptsByType(scripts,kind) {
        if (readOnlyHistory) rejectRewindEdit();
        if (kind!==scriptTypes.SCOPED) throw new Error('Global and preset regex lists are read-only');
        if (!config.session || !isScopedScriptsAllowed(cardOwner) || !Array.isArray(scripts) ||
            scripts.some(r=>!r || typeof r!=='object' || Array.isArray(r)))
          throw new Error('An editable current character and its complete script list are required');
        if (savingScoped) throw new Error('A character regex review is already pending');
        savingScoped=true;
        const expected=regexAccess.revision;
        try {
          const reply=await call({type:'replaceTavernRegexes',scope:'character',session:config.session,
            avatar:bookAvatar,revision:expected,rows:copy(scripts)});
          if (!isScopedScriptsAllowed(cardOwner) || !validRegexAccess(reply,reply?.rows))
            throw new Error('The character regex list could not be refreshed');
          const {rows,...access}=reply;
          characterRegexes=copy(rows);
          regexAccess=copy(access);
        } finally {
          savingScoped=false;
          publishScopedCopy();
        }
        if (types.SETTINGS_UPDATED && expected!==regexAccess.revision) await events.emit(types.SETTINGS_UPDATED);
      }
      function runRegexScript(script,text,{characterOverride}={}) {
        if(!script || script.disabled || script.enabled===false)return text;
        const row={...script,tavern:script.tavern??!script.native,find_regex:script.findRegex??script.find_regex,
          replace_string:script.replaceString??script.replace_string};
        if(!row.find_regex)return text;
        if(characterOverride)row.replace_string=String(row.replace_string??'').replace(/\{\{char\}\}/gi,()=>characterOverride);
        return regexReplace(String(text??''),row,compileRule(row));
      }
      async function updateTavernRegexesWith(fn,opts) {
        if(typeof fn!=='function')throw new TypeError('Expected a callback');
        if(scopeName(opts)!=='session')throw new Error('Choose the session regex list to make changes');
        const current=getTavernRegexes(opts);
        return replaceTavernRegexes((await fn(current))??current,opts);
      }
      const contextualRegex={updateTavernRegexesWith};
      Object.assign(helper,contextualRegex);
      Object.assign(window,contextualRegex);
      Object.assign(window.__stRegexModule,{SCRIPT_TYPES:scriptTypes,SCRIPT_TYPE_UNKNOWN:-1,getRegexScripts,
        getScriptsByType,isScopedScriptsAllowed,allowScopedScripts,saveScriptsByType,runRegexScript});
      const parseMesExamples=examples=>!examples || examples==='<START>'?[]:
        String(examples).replace(/^\s*<START>/i,'').split(/<START>/i).map(part=>'<START>\n'+part.trim()+'\n');
      function syncMesToSwipe(id) {
        const rows=getContext().chat || [], row=rows[id??rows.length-1], pos=row?.swipe_id;
        if(!Number.isInteger(pos) || typeof row?.swipes?.[pos]!=='string' ||
          !dictionary(row?.swipe_info?.[pos]) || readOnlyMessage(row))return false;
        if(metadata.tainted || rows.length>1)row.swipes[pos]=row.mes;
        const info=row.swipe_info[pos];
        for(const key of ['send_date','gen_started','gen_finished','extra'])info[key]=copy(row[key]);
        return true;
      }
      // Return HTML only through an actual HTML sanitizer, or escape the
      // plain display text. A message is not an extension script.
      function formatAsDisplayedMessage(input,options={}) {
        const rows=getContext().chat || [], id=typeof options==='number'?options:options?.message_id;
        const position=id==='last' || id==null ? rows.length-1 : Number(id);
        const row=rows[position];
        const kind=row?.is_user?'user_input':'ai_output';
        const depth=rows.length-1-position;
        const rendered=formatAsTavernRegexedString(input,kind,'display',{depth});
        const purifier=resolveLibrary('DOMPurify'), markdown=resolveLibrary('showdown');
        if(typeof purifier?.sanitize==='function' && typeof markdown?.Converter==='function') {
          return String(purifier.sanitize(new markdown.Converter({simpleLineBreaks:true}).makeHtml(rendered)));
        }
        return htmlEscape(rendered).replace(/\r\n?|\n/g,'<br>');
      }
      helper.formatAsDisplayedMessage=window.formatAsDisplayedMessage=formatAsDisplayedMessage;
      function updateMessageBlock(id,message,options={}) {
        const rows=getContext().chat || [], index=Number(id), row=rows[index];
        if(!row || readOnlyMessage(row) || (message?.turn_id && message.turn_id!==row.turn_id))
          throw new Error('Message is not editable');
        const text=message?.mes ?? message?.message;
        if(typeof text!=='string')throw new Error('Expected message text');
        if(readOnlyHistory && !pendingUser(row))rejectRewindEdit();
        if(typeof helper.setChatMessages!=='function')throw new Error('Message editing unavailable');
        const result=helper.setChatMessages([{message_id:index,message:text}]);
        if(options.rerenderMessage!==false) {
          const block=document.getElementById?.('chat')?.querySelector?.('.mes[mesid="'+index+'"] .mes_text');
          if(block)block.textContent=text;
        }
        return result;
      }
      let externalController=null, sendPressed=false;
      const setSendButtonState=value=>{
        sendPressed=!!value;
        refreshHostBindings('is_send_press');
        const button=document.getElementById?.('send_but');
        if(button)button.disabled=sendPressed;
      };
      function activateSendButtons(){
        setSendButtonState(false);
        if(document.body?.dataset)delete document.body.dataset.generating;
      }
      function deactivateSendButtons(){
        setSendButtonState(true);
        if(document.body?.dataset)document.body.dataset.generating='true';
      }
      function stopGeneration() {
        const script=scriptGeneration;
        script?.controller.abort();
        const bound=externalController;
        externalController=null;
        bound?.abort();
        if(script)return true;
        return !!streamingProcessor?.onStopStreaming() || !!helper.stopGeneration?.() || !!bound;
      }
      const setExternalAbortController=controller=>{
        if(controller!=null && typeof controller.abort!=='function')throw new Error('Expected an AbortController');
        externalController=controller;
      };
      const popupTypes=window.POPUP_TYPE || {TEXT:1,CONFIRM:2,INPUT:3,DISPLAY:4,CROP:5};
      const popupResults={AFFIRMATIVE:1,NEGATIVE:0,CANCELLED:null};
      for(let i=1;i<=9;i++)popupResults['CUSTOM'+i]=1000+i;
      const chatSettings=()=>getContext().chatCompletionSettings || window.__stOpenAIModule?.oai_settings || {};
      function parseExampleIntoIndividual(example,appendNamesForGroup=true) {
        const live=getContext(), user=live.name1, current=currentCharacterName();
        const names=[...new Set([user,current,...(groupId?characters.map(person=>person.name):[])].filter(Boolean))];
        const output=[];
        let speaker='', lines=[];
        const flush=()=>{
          if(!speaker)return;
          const text=lines.join('\n').trim();
          output.push({role:'system',name:speaker===user?'example_user':'example_assistant',
            content:appendNamesForGroup && groupId?speaker+': '+text:text});
          lines=[];
        };
        for(const line of String(example??'').replace(/\r/g,'').split('\n')){
          const name=names.find(key=>line.startsWith(key+':'));
          if(!name){if(speaker)lines.push(line);continue;}
          if(name!==speaker){flush();speaker=name;lines.push(line.slice(name.length+1));}
          else lines.push(line);
        }
        flush();
        return output;
      }
      // Independent text-only preparation. The host must never fetch another
      // character, read hidden chat rows or start a generation for this API.
      async function prepareOpenAIMessages(input={},dryRun=false) {
        const manager=window.__stOpenAIModule?.promptManager || promptFacade;
        const character=manager.activeCharacter;
        if(dryRun && !character)return [null,false];
        if(input.quietImage || !Array.isArray(input.messages ?? []) || !Array.isArray(input.messageExamples ?? []))
          throw new TypeError('Only text prompts and dialogue examples are supported');
        const state=manager.serviceSettings || chatSettings();
        const live=getContext(), type=input.type || 'normal';
        // Re-read the manager so an extension's temporary collection is
        // honored during its dry run and is not retained afterwards.
        const collection=manager.getPromptCollection?.(type);
        const prepared=Array.isArray(collection?.collection)?collection.collection:null;
        const order=prepared ?? activeOrder(state,character);
        if(!prepared && (!order.length || !Array.isArray(state.prompts)))throw new Error('No active text prompt order');
        const variables={char:input.name2 || currentCharacterName(),user:live.name1 || '',description:input.charDescription,
          personality:input.charPersonality,scenario:input.scenario,persona:powerUser.persona_description,
          lastchatmessage:input.cyclePrompt};
        const expand=(value,original='')=>String(value??'').replace(/\{\{(user|char|persona|description|scenario|personality|lastChatMessage|original)\}\}/gi,
          (_,key)=>key.toLowerCase()==='original'?original:String(variables[key.toLowerCase()]??''));
        const world=value=>value && state.wi_format?String(state.wi_format).replace(/\{0\}/g,()=>String(value)):value;
        const slots={charDescription:input.charDescription,
          charPersonality:input.charPersonality && state.personality_format?expand(state.personality_format):input.charPersonality,
          scenario:input.scenario && state.scenario_format?expand(state.scenario_format):input.scenario,
          worldInfoBefore:world(input.worldInfoBefore),worldInfoAfter:world(input.worldInfoAfter),
          personaDescription:(powerUser.persona_description_position??0)===personaPositions.IN_PROMPT?variables.persona:''};
        const asRole=value=>{
          const role=typeof value==='number'?['system','user','assistant'][value]:(value || 'system');
          if(!['system','user','assistant'].includes(role))throw new Error('Unsupported text prompt role');
          return role;
        };
        const row=(role,content,name)=>{
          if(typeof content!=='string')throw new TypeError('Expected a text prompt');
          return {role:asRole(role),content,...(name?{name:String(name)}:{})};
        };
        const history=(input.messages || []).map((value,index)=>{
          if(!value?.role || value.tool_calls || value.function_call || value.invocations?.length || value.media?.length)
            throw new Error('Only text history is supported');
          if(typeof value.content!=='string')throw new TypeError('Expected a text prompt');
          const prompt={...value,identifier:'chatHistory-'+(input.messages.length-index)};
          const preparedRow=manager.preparePrompt?.(prompt) ?? prompt;
          return row(preparedRow.role,preparedRow.content,state.names_behavior===1?preparedRow.name:null);
        });
        const templates=new Map((prepared ?? state.prompts).map(p=>[p.identifier,p]));
        const positions=[], depthRows=[], lead=[], follow=[], tail=[];
        const depth=(item,content,priority)=>{
          const at=Number(item.depth??item.injection_depth??0);
          if(!Number.isSafeInteger(at) || at<0 || !Number.isFinite(priority))throw new Error('Invalid prompt depth or order');
          depthRows.push({at,priority,...row(item.role,content)});
        };
        const injections=input.extensionPrompts ?? extensionPrompts;
        for(const item of Object.values(injections)){
          if(!item?.value || item.position===promptTypes.NONE)continue;
          if(typeof item.filter==='function' && !await item.filter())continue;
          if(item.position===promptTypes.IN_CHAT || item.position==='in_chat')depth(item,item.value,100);
          else if(item.position===promptTypes.BEFORE_PROMPT || item.position==='before_prompt')lead.push(row(item.role,item.value));
          else if(item.position===promptTypes.IN_PROMPT || item.position==='after_prompt')follow.push(row(item.role,item.value));
        }
        const add=(list,content,role='system')=>{if(content)list.push(row(role,content));};
        const seen=new Set();
        for(const entry of order) {
          const id=entry.identifier;
          if(seen.has(id))continue;
          seen.add(id);
          const template=templates.get(id);
          if(prepared ? manager.isPromptDisabledForActiveCharacter?.(id) :
             (!(entry.enabled ?? template?.enabled ?? true) || template?.disabled ||
               (template?.injection_trigger?.length && !template.injection_trigger.includes(type))))continue;
          if(id==='chatHistory' || id==='dialogueExamples' && template?.marker!==false){positions.push(id);continue;}
          if(!template)continue;
          const marker=template.marker!==false && own(slots,id);
          const override=template.forbid_overrides?null:id==='main'?input.systemPromptOverride:
            id==='jailbreak'?input.jailbreakPromptOverride:null;
          const content=marker?slots[id]:override?expand(override,expand(template.content)):expand(template.content);
          const block=[];
          if(id==='main')block.push(...lead);
          add(block,content,template.role);
          if(id==='main')block.push(...follow);
          if(template.injection_position===promptPositions.ABSOLUTE){
            for(const value of block)depth({...template,role:value.role},value.content,Number(template.injection_order??100));
          } else positions.push(...block);
        }
        if(input.bias)add(positions,expand(input.bias),'assistant');
        if(type==='impersonate')add(tail,expand(state.impersonation_prompt));
        if(type==='continue' && input.cyclePrompt)add(tail,expand(state.continue_nudge_prompt));
        add(tail,expand(input.quietPrompt));
        const examples=[];
        if(positions.includes('dialogueExamples'))for(const values of input.messageExamples || []){
          if(!Array.isArray(values))throw new TypeError('Expected blocks of dialogue examples');
          if(!values.length)continue;
          const block=[];
          add(block,expand(state.new_example_chat_prompt));
          for(const value of values)block.push(row('system',value.content,value.name));
          examples.push(block);
        }
        // The API supplies newest-first history. Attach depth N immediately
        // before the last N messages, without iterating through empty depths.
        const historyStart=[], historyEnd=[], recent=[];
        if(positions.includes('chatHistory')){
          add(historyStart,expand(groupId?state.new_group_chat_prompt:state.new_chat_prompt));
          if(groupId && type!=='impersonate')add(historyEnd,expand(state.group_nudge_prompt));
          const rank=['system','user','assistant'];
          depthRows.sort((a,b)=>a.at-b.at || b.priority-a.priority || rank.indexOf(a.role)-rank.indexOf(b.role));
          const grouped=[];
          for(const value of depthRows){
            const prior=grouped.at(-1);
            if(prior && prior.at===value.at && prior.priority===value.priority && prior.role===value.role)
              prior.content+='\n'+value.content;
            else grouped.push({...value});
          }
          let cursor=0;
          for(const injected of grouped){
            while(cursor<history.length && cursor<injected.at)recent.push(history[cursor++]);
            recent.push(row(injected.role,injected.content));
          }
          while(cursor<history.length)recent.push(history[cursor++]);
        } else if(history.length)throw new Error('Chat history is disabled in the active prompt order');
        const cost=items=>items.reduce((sum,value)=>sum+estimateCount(value),0);
        const windowSize=Number(state.openai_max_context), reserve=Number(state.openai_max_tokens);
        let remaining=windowSize>0?windowSize-(reserve>0?reserve:0):Infinity;
        remaining-=cost(positions.filter(item=>typeof item!=='string'))+cost(historyStart)+cost(historyEnd)+cost(tail);
        if(remaining<0)throw new Error('Estimated mandatory prompts exceed the context window');
        const kept=[], dialogue=[];
        const keepHistory=()=>{
          for(const message of recent){
            const n=estimateCount(message);
            if(n>remaining)break;
            remaining-=n;kept.push(message);
          }
        };
        const keepExamples=()=>{
          for(const block of examples){
            const n=cost(block);
            if(n>remaining)break;
            remaining-=n;
            for(const message of block)dialogue.push(message);
          }
        };
        if(powerUser.pin_examples){keepExamples();keepHistory();}else{keepHistory();keepExamples();}
        const chat=positions.flatMap(value=>value==='chatHistory'?historyStart.concat(kept.reverse(),historyEnd):
          value==='dialogueExamples'?dialogue:[value]).concat(tail);
        if(manager===promptFacade)manager.setChatCompletion({
          getMessages:()=>chat,getOverriddenPrompts:()=>collection?.overriddenPrompts || []
        });
        const ready={chat,dryRun:!!dryRun};
        if(types.CHAT_COMPLETION_PROMPT_READY)await events.emit(types.CHAT_COMPLETION_PROMPT_READY,ready);
        if(!Array.isArray(ready.chat))throw new Error('Expected prepared chat messages');
        return [ready.chat,{estimated:true,total:cost(ready.chat),droppedHistoryAndInjections:recent.length-kept.length}];
      }
      let currentGeneration=null, currentTransfer=null, streamingProcessor=null;
      let onlineStatus='no_connection', onlineModel='';
      function beginHostGeneration(id) {
        currentGeneration?.controller.abort();
        if(currentTransfer)endHostTransfer(currentTransfer.id,false);
        const controller=new AbortController();
        currentGeneration={id,controller};
        return scriptGeneration?.options || {signal:controller.signal};
      }
      function completeHostGeneration(id) {
        if(currentGeneration?.id!==id)return;
        currentGeneration=null;
      }
      function beginHostTransfer(id,controller,streaming) {
        if(currentTransfer)endHostTransfer(currentTransfer.id,false);
        const generation=currentGeneration;
        const token=currentTransfer={id,controller,generation,stopped:false,finished:false};
        function onStopStreaming() {
          if(token!==currentTransfer || token.finished || token.stopped)return false;
          controller.abort();
          return true;
        }
        controller.signal.addEventListener('abort',()=>{
          if(token!==currentTransfer || token.finished || token.stopped)return;
          token.stopped=true;
          generation?.controller.abort();
          refreshHostBindings('streamingProcessor');
        },{once:true});
        streamingProcessor=streaming?{
          get isStopped(){return token.stopped;},get isFinished(){return token.finished;},
          abortController:controller,onStopStreaming
        }:null;
        refreshHostBindings('streamingProcessor');
      }
      function recordHostStatus(id,status) {
        if(!currentTransfer || currentTransfer.id!==id || currentTransfer.stopped)return;
        const settings=chatSettings();
        onlineModel=String(settings.model || settings.openai_model || settings.custom_model || '');
        onlineStatus=status>=200 && status<300 ? onlineModel || 'connected' : 'no_connection';
        refreshHostBindings('online_status');
      }
      function hostOnlineStatus() {
        const settings=chatSettings();
        return onlineModel===String(settings.model || settings.openai_model || settings.custom_model || '') ?
          onlineStatus:'no_connection';
      }
      function endHostTransfer(id,succeeded) {
        const token=currentTransfer;
        if(!token || token.id!==id)return;
        if(succeeded && !token.stopped)token.finished=true;
        else token.controller.abort();
        currentTransfer=null;
        refreshHostBindings('streamingProcessor');
      }
      let scriptGeneration=null;
      // Work with the visible page's own input field. Never borrow the
      // player's private theater composer or pass a provider override.
      async function requestTurn(mode,options,chat,ticket,signal) {
        if(!checkpoint.revision || !config.session || config.manual || readOnlyHistory)
          throw new Error('Open the current extension panel in the theater');
        if(scriptGeneration!==ticket || currentGeneration || pendingRow || transcriptSaving ||
           metadataWrite || queuedMetadata || pendingMessages.size || queuedChatSave)
          throw new Error('Finish the current generation or chat save first');
        if(Object.keys(options).some(key=>!['signal','force_chid','depth','automatic_trigger'].includes(key)) ||
           options.automatic_trigger || (options.depth!=null && (!Number.isSafeInteger(options.depth) || options.depth<0)))
          throw new Error('Use the theater for unsupported generation options');
        if(groupId)requireGroup(groupId);
        const last=chat.at(-1);
        if(mode!=='normal' && (!messageKey(last) || last.is_user || readOnlyMessage(last)))
          throw new Error('Select a visible reply in the theater');
        const payload={type:'generatePluginTurn',session:config.session,revision:checkpoint.revision,
          generationType:mode,forceGroup:!!groupId,tip:last?.sequence===0?null:(last?.turn_id ?? null),
          action:mode==='normal'?String(document.getElementById?.('send_textarea')?.value || ''):''};
        const unsaved=transcriptEdit(chat);
        if(unsaved) {
          const patch=JSON.parse(unsaved);
          if(mode!=='continue' || patch.kind!=='revise' || patch.user || patch.turn!==payload.tip ||
             patch.variables || !sameJSON(readMetadata(),checkpoint.data) ||
             !sameJSON(messageData(last),messageBases.get(last) || {}))
            throw new Error('Review and save edits in the theater before generating');
          const line=patch.lines[0];
          payload.proposed=JSON.stringify({turn:patch.turn,swipe:patch.swipe,previous:patch.previous,
            text:line.text,extra:line.extra});
        }
        if(mode==='continue')ticket.tip={row:last,id:payload.tip,sequence:last.sequence,swipe:last.swipe_id ?? 0};
        ticket.options={...options,signal};
        const epoch=transcriptEpoch;
        try {
          const reply=await call(payload,undefined,ticket.controller.signal);
          if(typeof reply?.text!=='string' || !reply.text.trim())
            throw new Error('Missing committed reply from the theater');
          return reply.text;
        } catch(error) {
          // The native receipt may have raced a new local edit. Roll back only
          // the exact unsent proposal on its original page.
          if(unsaved && epoch===transcriptEpoch && chat===getContext().chat) {
            try {if(unsaved===transcriptEdit(chat))restoreTranscript(chat);} catch (_) {}
          }
          if(ticket.controller.signal.aborted || signal.aborted || error?.message==='AbortError')throw abortError();
          throw error;
        }
      }
      async function generateGroupWrapper(byAutoMode=false,type=null,params={}) {
        requireGroup(groupId);
        if(byAutoMode || groupGeneration!==null)throw new Error('Start a manual turn for the selected group speaker');
        return Generate(type || 'normal',params);
      }
      async function Generate(type='normal',options={},dryRun=false) {
        const mode=String(type || 'normal').toLowerCase();
        if(!dictionary(options) || typeof dryRun!=='boolean')throw new TypeError('Expected generation options');
        if(!['normal','quiet','continue','regenerate','impersonate','swipe'].includes(mode))
          throw new Error('Unknown generation type');
        if(!dryRun && mode==='impersonate')throw new Error('Use the theater to review a player draft');
        if(options.quietImage || options.jsonSchema || options.quietToLoud)
          throw new Error('Only text context can be prepared here');
        if(scriptGeneration)throw new Error('Prompt preparation is already in progress');
        const context=getContext(), chat=context.chat;
        if(!Array.isArray(chat) || !hasBoundCharacterSelection() ||
           (options.force_chid!=null && String(options.force_chid)!==String(chid)))
          throw new Error('Generation needs the projected speaker');
        const ticket=scriptGeneration={controller:new AbortController()};
        const signal=options.signal ?? ticket.controller.signal;
        const assertActive=()=>{
          if(signal.aborted || ticket.controller.signal.aborted || scriptGeneration!==ticket ||
             chat!==getContext().chat || !hasBoundCharacterSelection())throw abortError();
        };
        const emit=async (type,...values)=>{
          if(type)await events.emit(type,...values);
          assertActive();
        };
        const cancel=()=>ticket.controller.abort();
        try {
          assertActive();
          if(signal!==ticket.controller.signal)signal.addEventListener('abort',cancel,{once:true});
          if(!dryRun && mode!=='quiet') {
            const text=await requestTurn(mode,options,chat,ticket,signal);
            assertActive();
            return text;
          }
          const eventOptions={...options,signal};
          await emit(types.GENERATION_STARTED,mode,eventOptions,dryRun);
          await emit(types.GENERATION_AFTER_COMMANDS,mode,eventOptions,dryRun);
          const current=characters[chid]?.data ?? characters[chid] ?? {};
          const state=chatSettings();
          const visible=chat.filter(m=>m && !m.is_system && typeof m.mes==='string').reverse();
          const messages=visible.map((m,depth)=>({
            role:m.is_user?'user':'assistant',name:m.name || (m.is_user?context.name1:context.name2),
            content:getRegexedString(m.mes,m.is_user?regexPlacement.USER_INPUT:regexPlacement.AI_OUTPUT,
              {depth,isMarkdown:false,isPrompt:true})
          }));
          const budget=Number(state.openai_max_context ?? context.maxContext)-Number(state.openai_max_tokens || 0);
          const lore=catalog.global.length || catalog.persona.length || catalog.character.length || metadata[METADATA_KEY];
          const world=lore && budget>0?await checkWorldInfo(messages.map(row=>row.content),budget,true,{
            trigger:mode,personaDescription:powerUser.persona_description,characterDescription:current.description,
            characterPersonality:current.personality,scenario:current.scenario
          }):{};
          assertActive();
          const prompts={...extensionPrompts};
          for(const [i,value] of (world.WIDepthEntries || []).entries())
            prompts['__yj_world_depth_'+i]={position:promptTypes.IN_CHAT,depth:value.depth,
              role:value.role,value:value.entries.join('\n')};
          const examples=parseMesExamples(current.mes_example).map(text=>parseExampleIntoIndividual(text));
          const [chatPrompt]=await prepareOpenAIMessages({type:mode,messages,messageExamples:examples,
            extensionPrompts:prompts,charDescription:current.description,charPersonality:current.personality,
            scenario:current.scenario,name2:context.name2,quietPrompt:options.quiet_prompt,
            cyclePrompt:messages[0]?.content,worldInfoBefore:world.worldInfoBefore,worldInfoAfter:world.worldInfoAfter},dryRun);
          assertActive();
          if(!Array.isArray(chatPrompt))throw new Error('No active character prompt');
          const data={prompt:chatPrompt};
          await emit(types.GENERATE_AFTER_DATA,data,dryRun);
          if(dryRun)return;
          if(!Array.isArray(data.prompt))throw new Error('Expected prepared chat messages');
          const result=await structuredGeneration({prompt:data.prompt,signal:ticket.controller.signal});
          assertActive();
          await emit(types.GENERATION_ENDED,chat.length-1);
          return result;
        } finally {
          signal?.removeEventListener?.('abort',cancel);
          if(scriptGeneration===ticket)scriptGeneration=null;
        }
      }
      const callPopup=(html,type,input,opts)=>helper.callGenericPopup(html,type,input,opts);
      function baseChatReplace(text,name1Override=null,name2Override=null){
        if(!text || typeof text!=='string')return text;
        const live=getContext(), user=name1Override ?? live.name1, char=name2Override ?? currentCharacterName();
        const env={user,char,USER:user,CHAR:char,User:user,Char:char,name1Override,name2Override,replaceCharacterCard:false};
        let value=evaluateMacros(text,env).replace(/\r/g,'');
        if(powerUser.collapse_newlines)value=value.replace(/\n{2,}/g,'\n');
        return value;
      }
      async function processCommands(message,run=slashAPI.executeSlashCommands) {
        if(typeof message!=='string' || !message.trim().startsWith('/'))return false;
        await run(message.trim());
        return true;
      }
      const scriptAPI={...variableModule,...contextualRegex,...cardFieldAPI,findChar,getCurrentUserHandle,updateMessageBlock,
        select_selected_character,
        default_avatar,default_user_avatar,getThumbnailUrl,baseChatReplace,processCommands,Generate,addOneMessage,deleteLastMessage,setCharacterId,setCharacterName,
        getExtensionPromptMaxDepth:()=>Math.min(10000,Math.max(1,...Object.values(extensionPrompts).map(x=>Number(x?.depth)||0))),
        extension_prompt_types:promptTypes,extension_prompt_roles:promptRoles,depth_prompt_depth_default:4,
        depth_prompt_role_default:'system',activateSendButtons,deactivateSendButtons,setSendButtonState,
        setExternalAbortController,stopGeneration,syncMesToSwipe,parseMesExamples,formatAsDisplayedMessage,
        getMessageTimeStamp:messageTime,saveChatDebounced,cancelDebouncedChatSave,callPopup,
        isStreamingEnabled:()=>!!(chatSettings().stream_openai??chatSettings().stream),
        main_api:ctx.mainApi || 'openai',accountStorage,
        getOneCharacter:async avatar=>characters.find(row=>row.avatar===avatar),unshallowCharacter:async id=>getCharacter(id),
        getVariables:unscoped.getVariables,replaceVariables:unscoped.replaceVariables};
      // Independent requests are always reviewed by the native model
      // approval path. No plugin URL, header, or key can select credentials.
      const parameterKeys=['model','max_tokens','max_completion_tokens','temperature','top_p','top_k',
        'presence_penalty','frequency_penalty','reasoning_effort','stop','repetition_penalty','seed'];
      const abortError=()=>new DOMException('Aborted','AbortError');
      function createGenerationParameters(settings,model,type,messages) {
        const state=settings || chatSettings();
        if(!Array.isArray(messages))throw new TypeError('Expected chat messages');
        const data={messages:copy(messages),model:model || getChatCompletionModel(state),
          chat_completion_source:state.chat_completion_source || 'openai',stream:!!state.stream_openai};
        for(const [key,alias] of Object.entries({max_tokens:'openai_max_tokens',temperature:'temp_openai',
          top_p:'top_p_openai',top_k:'top_k_openai',presence_penalty:'pres_pen_openai',frequency_penalty:'freq_pen_openai'})){
          const value=state[alias] ?? state[key];
          if(typeof value==='number' && Number.isFinite(value))data[key]=value;
        }
        return {generate_data:data};
      }
      const rejectedControls=['proxy_password','custom_key','api_key','apiKey','key','password','headers','cookie',
        'authorization','custom_include_body','custom_exclude_body','custom_include_headers','custom_headers'];
      function requestedEndpoint(data) {
        const custom=data.custom_api;
        if(rejectedControls.some(key=>data[key]!=null && data[key]!=='') ||
           (custom!=null && (typeof custom!=='object' || Array.isArray(custom) ||
            Object.keys(custom).some(key=>!['apiurl','url','model'].includes(key)))))
          throw new Error('Use a reviewed model profile without keys, headers or custom body');
        const values=[data.custom_url,data.reverse_proxy,custom?.apiurl,custom?.url].filter(value=>value!=null && value!=='');
        if(!values.length)return null;
        const value=values[0];
        if(typeof value!=='string' || values.some(item=>item!==value))throw new Error('Conflicting model addresses');
        const local=residentAddress(value);
        const raw=local.replace(/^(?:https?:\/\/localhost)?\/proxy\//,'');
        let url;
        try {url=new URL(value===raw?raw:decodeURIComponent(raw));} catch {throw new Error('Invalid model address');}
        if(!['https:','http:'].includes(url.protocol) || url.username || url.password || url.search || url.hash)
          throw new Error('Invalid model address');
        return local;
      }
      function makeGeneration(data,owner) {
        if(data.tools?.length || data.functions?.length || data.function_call || data.tool_choice ||
          data.json_schema || data.response_format && data.response_format.type!=='text' || Number(data.n??1)!==1)
          throw new Error('Use the main conversation for tool, schema or multi-candidate requests');
        const target=requestedEndpoint(data);
        if(!Array.isArray(data.messages) || !data.messages.length)throw new Error('Expected chat messages');
        const rows=data.messages.map(message=>{
          if(!message || !['user','assistant','system'].includes(message.role) || typeof message.content!=='string' ||
             message.tool_calls || message.function_call)
            throw new TypeError('Expected chat messages with a role and text');
          return {role:message.role,content:message.content};
        });
        const parameters={};
        for(const key of parameterKeys)if(data[key]!=null && data[key]!=='')parameters[key]=copy(data[key]);
        if(data.custom_api?.model) {
          if(parameters.model && parameters.model!==data.custom_api.model)throw new Error('Conflicting requested models');
          parameters.model=data.custom_api.model;
        }
        const payload={type:'generateRaw',messages:rows,parameters,
          taskID:owner?.commands?owner.id:'',scope:owner?.scope || 'preset'};
        if(target)payload.customAPI={apiurl:String(target),model:data.model || data.custom_api?.model};
        return payload;
      }
      async function structuredGeneration(opts,owner) {
        if(owner?.frameActive && !owner.frameActive())throw abortError();
        const data={messages:opts.prompt,stream:!!chatSettings().stream_openai};
        for(const key of parameterKeys)if(opts[key]!=null)data[key]=opts[key];
        if(opts.responseLength!=null)data.max_tokens=opts.responseLength;
        if(opts.systemPrompt || opts.system_prompt)data.messages=[{role:'system',content:opts.systemPrompt || opts.system_prompt},...data.messages];
        for(const key of [...rejectedControls,'custom_api','custom_url','reverse_proxy','tools','functions',
          'tool_choice','function_call','json_schema','response_format','n'])if(opts[key]!=null)data[key]=opts[key];
        if(types.CHAT_COMPLETION_SETTINGS_READY)await events.emit(types.CHAT_COMPLETION_SETTINGS_READY,data);
        if(opts.signal?.aborted || (owner?.frameActive && !owner.frameActive()))throw abortError();
        const payload=makeGeneration(data,owner);
        if(owner?.commands)return taskGeneration(payload,owner,opts.id,owner.frameActive,opts.signal);
        const result=await call(payload,undefined,opts.signal);
        if(opts.signal?.aborted || (owner?.frameActive && !owner.frameActive()))throw abortError();
        return result;
      }
      const scriptGenerate=opts=>Array.isArray(opts?.prompt)?structuredGeneration(opts,null):original.generateRaw(opts);
      function chatServiceFor(owner) {
        const active=()=>!owner?.frameActive || owner.frameActive();
        return class ChatCompletionService {
          static TYPE='openai';
          static createRequestData(input={}) {
            return Object.fromEntries(Object.entries({stream:false,use_sysprompt:true,...input})
              .filter(([,v])=>v!==undefined));
          }
          static async processRequest(data,options={},extract=true,signal=null) {
            if(options?.presetName && options.presetName!==getLoadedPresetName())throw new Error('Preset not active');
            return this.sendRequest(this.createRequestData(data),extract,signal);
          }
          static async sendRequest(input,extract=true,signal=null) {
            if(signal?.aborted || !active())throw abortError();
            const payload=makeGeneration(input,owner);
            if(!input.stream) {
              const output=await call(payload,undefined,signal);
              if(signal?.aborted || !active())throw abortError();
              const content=String(output??'');
              return extract ? {content} : {choices:[{message:{role:'assistant',content}}]};
            }
            let started=false;
            return async function* readChat() {
              if(started)throw new Error('Stream already read');
              started=true;
              if(signal?.aborted || !active())throw abortError();
              const stop=new AbortController();
              const cancel=()=>stop.abort();
              signal?.addEventListener('abort',cancel,{once:true});
              let pending=[],wake=null,done=false,failure,last='';
              function advance(text) {
                if(!done && typeof text==='string' && text!==last && text) {
                  pending.push(text);last=text;
                }
                wake?.();
              }
              try {
                const receive=async()=>{
                  try {advance(await call(payload,advance,stop.signal));}
                  catch(error){failure=error;}
                  finally {done=true;wake?.();}
                };
                void receive();
                while(true) {
                  if(stop.signal.aborted || !active())throw abortError();
                  if(pending.length) {
                    const list=pending;
                    pending=[];
                    for(const text of list) {
                      if(stop.signal.aborted || !active())throw abortError();
                      yield {text,swipes:[],state:{}};
                    }
                    continue;
                  }
                  if(failure)throw failure;
                  if(done)return;
                  await new Promise(resolve=>{wake=resolve;});
                  wake=null;
                }
              } finally {
                signal?.removeEventListener('abort',cancel);
                if(!done)cancel();
              }
            };
          }
        };
      }
      const ChatCompletionService=chatServiceFor(null);
      helper.generateRaw=window.generateRaw=scriptGenerate;
      const baseContext = () => {
        const live=getContext();
        return {...live,...toolAPI,...slashAPI,...macroAPI,...templateAPI,...sharedAPI,...scriptAPI,
          get streamingProcessor(){return streamingProcessor;},get onlineStatus(){return hostOnlineStatus();},
          ChatCompletionService,mainApi:scriptAPI.main_api,extensionTypes,characters,worldInfo,modules:extrasModules,
          getApiUrl,doExtrasFetch,
          variables,characterId:selectedID,name2:currentCharacterName(),name1:currentUserName(),userAvatar:currentUserAvatar(),groupId,groups,
          promptManager:live.promptManager || window.promptManager || promptFacade,
          eventTypes:types,event_types:types,extensionPrompts,setExtensionPrompt,getChatMessages,
          setChatMessages:helper.setChatMessages,setChatMessage:helper.setChatMessage,
          chatId:config.session,chatName:config.session,currentChatId:config.session,
          getCurrentChatId:()=>config.session,chatMetadata:metadata,powerUserSettings:powerUser,extensionSettings:settings,
          saveSettings:window.SillyTavern.saveSettings,saveSettingsDebounced:window.SillyTavern.saveSettingsDebounced,
          generate:Generate,generateRaw:helper.generateRaw,generateQuietPrompt:helper.generateQuietPrompt,
          substituteParams:helper.substituteParams || live.substituteParams};
      };
      window.SillyTavern.getContext=baseContext;
      installSettingsAPI();
      Object.assign(window,toolAPI,{getContext:baseContext});
      Object.assign(window.__stScriptModule,{...toolAPI,...slashAPI,...macroAPI,...templateAPI,getContext:baseContext,
        getRequestHeaders,getCharaFilename,getTokenCountAsync,getPresetManager,characters,groups,selected_group:groupId,
        saveChat,saveChatConditional:saveChat,saveMetadata:saveWorldMetadata,
        saveSettings:window.SillyTavern.saveSettings,saveSettingsDebounced:window.SillyTavern.saveSettingsDebounced,
        getCurrentChatId:()=>config.session,chat_metadata:metadata,extension_prompts:extensionPrompts,
        substituteParams:baseContext().substituteParams,generateQuietPrompt:helper.generateQuietPrompt,
        setExtensionPrompt:helper.setExtensionPrompt,saveMetadataDebounced:baseContext().saveMetadataDebounced});
      Object.defineProperty(window.__stScriptModule,'chat',{enumerable:true,get:()=>getContext().chat});
      Object.assign(window.__stScriptModule,{eventSource:events,event_types:types});
      window.getApiUrl ??= getApiUrl;
      window.doExtrasFetch ??= doExtrasFetch;
      window.__stExtensionsModule={...templateAPI,getContext:baseContext,extension_settings:settings,modules:extrasModules,
        getApiUrl,doExtrasFetch,
        saveMetadataDebounced,saveSettingsDebounced:window.SillyTavern.saveSettingsDebounced};
      window.__stSlashModule=slashAPI;
      window.__stToolsModule=toolAPI;
      window.__stPopupModule={callGenericPopup:helper.callGenericPopup,POPUP_TYPE:popupTypes,POPUP_RESULT:popupResults};
      window.__stPowerUserModule={power_user:baseContext().powerUserSettings};
      window.__stUtilsModule={delay:ms=>new Promise(resolve=>setTimeout(resolve,ms)),
        debounce:(fn,ms=0)=>{let timer;return function(...args){clearTimeout(timer);timer=setTimeout(()=>fn.apply(this,args),ms);};},
        uuidv4:freshUUID,escapeRegex:s=>String(s).replace(/[.*+?^$()|[\]\\]/g,'\\$&')};
      Object.assign(window.__stWorldInfoModule ||= {},{world_info:worldInfo,world_names:catalog.names,
        selected_world_info:catalog.global,loadWorldInfo,saveWorldInfo,updateWorldInfoList,getWorldInfoSettings,
        createNewWorldInfo,deleteWorldInfoEntry,convertCharacterBook,checkWorldInfo,
        reloadEditor,charUpdatePrimaryWorld,onWorldInfoChange,
        METADATA_KEY,worldInfoCache,newWorldInfoEntryTemplate,createWorldInfoEntry,getFreeWorldEntryUid,
        originalWIDataKeyMap,setWIOriginalDataValue});
      if (window.__stOpenAIModule) {
        const openai_settings=[],openai_setting_names=Object.create(null);
        function refreshActivePreset(){
          const name=getLoadedPresetName();
          for(const key of Object.keys(openai_setting_names))delete openai_setting_names[key];
          openai_settings.length=0;
          // Other presets' private prompts never enter this page implicitly.
          if(name) {
            openai_setting_names[name]=0;
            openai_settings.push(copy(chatSettings()));
          }
        }
        Object.assign(window.__stOpenAIModule,{getChatCompletionModel,chat_completion_sources:chatSources,
          openai_setting_names,openai_settings,refreshActivePreset,createGenerationParameters,
          parseExampleIntoIndividual,prepareOpenAIMessages});
        refreshActivePreset();
        window.__stOpenAIModule.promptManager ??= window.promptManager || getContext().promptManager || promptFacade;
        window.__stOpenAIModule.sendOpenAIRequest=async (_type,messages)=>helper.generateRaw({ordered_prompts:messages});
      }
      window.__stContextModule={getContext:baseContext,default:baseContext};
      Object.assign(window.__stExtensionsModule,{extensionTypes,UNSET_VALUE,...cardFieldAPI});
      window.__stVariablesModule=variableModule;
      window.__stUserModule={getCurrentUserHandle};
      window.__stGroupModule={selected_group:groupId,groups,get is_group_generating(){return groupGeneration!==null;},saveGroupChat,editGroup,generateGroupWrapper};
      window.__stTimeModule={getMessageTimeStamp:messageTime};
      window.__stPersonaModule={get user_avatar(){return currentUserAvatar();},getUserAvatars,setUserAvatar,
        persona_description_positions:personaPositions};
      window.__stPromptModule={INJECTION_POSITION:promptPositions,PromptCollection};
      window.__stPresetModule={getPresetManager};
      window.__stStorageModule={accountStorage};
      window.__stTagsModule={tag_map:tagMap,getTagKeyForEntity};
      window.__stAuthorsNoteModule={NOTE_MODULE_NAME:'2_floating_prompt'};
      window.__stConstantsModule={IGNORE_SYMBOL:Symbol.for('ignore'),inject_ids:{
        STORY_STRING:'__STORY_STRING__',QUIET_PROMPT:'QUIET_PROMPT',DEPTH_PROMPT:'DEPTH_PROMPT',
        DEPTH_PROMPT_INDEX:index=>'DEPTH_PROMPT_'+index,CUSTOM_WI_DEPTH:'customDepthWI',
        CUSTOM_WI_DEPTH_ROLE:(depth,role)=>'customDepthWI_'+depth+'_'+role,CUSTOM_WI_OUTLET:key=>'customWIOutlet_'+key
      }};
      window.__stRequestModule={ChatCompletionService};
      Object.assign(window.__stScriptModule,scriptAPI);
      Object.defineProperties(window.__stScriptModule,{
        this_chid:{enumerable:true,get:()=>selectedID},
        name1:{enumerable:true,get:currentUserName},
        name2:{enumerable:true,get:currentCharacterName},
        user_avatar:{enumerable:true,get:currentUserAvatar},
        online_status:{enumerable:true,get:hostOnlineStatus},
        streamingProcessor:{enumerable:true,get:()=>streamingProcessor},
        is_send_press:{enumerable:true,get:()=>sendPressed},
        isChatSaving:{enumerable:true,get:()=>pendingMessages.size>0 || queuedChatSave!==null ||
          (typeof transcriptSaving==='number' && transcriptSaving>0)}
      });
      Object.assign(window.__stPowerUserModule,{persona_description_positions:personaPositions});
      Object.assign(window.__stUtilsModule,{download:safeDownload,findChar,getCharaFilename,saveBase64AsFile,
        getFileText:file=>file.text(),getSortableDelay:()=>window.matchMedia?.('(pointer: coarse)')?.matches?750:50});
      const hosts={
        'script.js':window.__stScriptModule,
        'lib.js':window.__stLibModule,
        'scripts/extensions.js':window.__stExtensionsModule,
        'scripts/st-context.js':window.__stContextModule,
        'scripts/events.js':window.__stScriptModule,
        'scripts/openai.js':window.__stOpenAIModule,
        'scripts/world-info.js':window.__stWorldInfoModule,
        'scripts/user.js':window.__stUserModule,
        'scripts/group-chats.js':window.__stGroupModule,
        'scripts/personas.js':window.__stPersonaModule,
        'scripts/RossAscends-mods.js':window.__stTimeModule,
        'scripts/PromptManager.js':window.__stPromptModule,
        'scripts/variables.js':window.__stVariablesModule,
        'scripts/custom-request.js':window.__stRequestModule,
        'scripts/preset-manager.js':window.__stPresetModule,
        'scripts/util/AccountStorage.js':window.__stStorageModule,
        'scripts/constants.js':window.__stConstantsModule,
        'scripts/tags.js':window.__stTagsModule,
        'scripts/authors-note.js':window.__stAuthorsNoteModule,
        'scripts/tool-calling.js':window.__stToolsModule,
        'scripts/tools.js':window.__stToolsModule,
        'scripts/popup.js':window.__stPopupModule,
        'scripts/power-user.js':window.__stPowerUserModule,
        'scripts/utils.js':window.__stUtilsModule,
        'scripts/extensions/regex/engine.js':window.__stRegexModule,
        'scripts/slash-commands.js':window.__stSlashModule,
        'scripts/macros.js':window.__stMacrosModule,
        'scripts/macros/macro-system.js':window.__stMacrosModule,
        'scripts/macros/engine/MacroEngine.js':window.__stMacrosModule,
        'scripts/macros/engine/MacroRegistry.js':window.__stMacrosModule
      };
      window.__yjImportHost=async specifier=>{
        const address=String(specifier);
        let path=residentAddress(address).replace(/^https?:\/\/localhost(?=\/)/i,'').replace(/^(?:\.\.?\/)+/,'').replace(/^\//,'').split(/[?#]/)[0];
        const parents=/^(?:\.\.\/)+/.test(address);
        if (address.startsWith('./') && path!=='script.js' && !path.startsWith('scripts/'))return import(address);
        if (parents && path==='regex/engine.js')path='scripts/extensions/'+path;
        if (parents && own(hosts,'scripts/'+path))path='scripts/'+path;
        if (/^(?:scripts\/)?slash-commands\/SlashCommand(?:Parser|Argument|NamedArgument|EnumValue|CommonEnumsProvider|Scope|Closure|ClosureResult|AbortController)?\.js$/.test(path)
            && (!address.startsWith('.') || address.startsWith('./scripts/') || parents))
          return window.__stSlashModule;
        if (own(hosts,path)) return hosts[path];
        return import(address);
      };
      function schema(fields) {
        if (!Array.isArray(fields)) return fields || {type:'object',properties:{}};
        const properties=Object.create(null),required=[];
        for (const row of fields) if(row && row.name) {
          properties[row.name]={type:row.type || 'string',description:row.description || ''};
          if (row.required) required.push(row.name);
        }
        return {type:'object',properties,required};
      }
      async function bootTool(id,binding) {
        if (!binding || binding.enabled !== true || binding.valid===false) return;
        try {
          let definition;
          if (binding.code?.trim()) {
            const code=binding.code.trim();
            definition=await new AsyncFunction('context',code.startsWith('{')?'return ('+code+');':code)(baseContext());
          } else if (binding.form?.actionBody?.trim()) {
            const f=binding.form;
            definition={...f,parameters:schema(f.parameters),action:new AsyncFunction('args',f.actionBody || ''),
                        formatMessage:f.formatMessageBody ? new AsyncFunction('args',f.formatMessageBody) : null};
          }
          if (definition) registerFunctionTool(definition);
          else if (!tools.has(binding.resolvedName)) throw new Error('Missing tool');
        } catch (_) {report('tool',id);}
      }
      const liveRequestHooks = () => {
        const map=events.events || {};
        return !!(map[types.CHAT_COMPLETION_PROMPT_READY]?.length || map[types.CHAT_COMPLETION_SETTINGS_READY]?.length ||
          map[types.GENERATE_BEFORE_COMBINE_PROMPTS]?.length || map[types.GENERATE_AFTER_DATA]?.length ||
          map[types.STREAM_TOKEN_RECEIVED]?.length);
      };
      function hasRequestWork() {
        return !!(macroDefs.size || (config.toolMode!==false && tools.size) || interceptors.size || liveRequestHooks() ||
          processors.FinalRequestProcessing?.enabled || processors.OutputPreprocessing?.enabled);
      }
      const newReply=()=>({request:null,tools:new Map(),raw:'',visible:'',hold:'',state:{},incremental:false,active:true});
      let standalone=newReply();
      function checkReply(reply) {
        if (!reply.active) throw new DOMException('Aborted','AbortError');
      }
      // SPreset exports callback expressions as well as function bodies. Running
      // an arrow as a body only creates the callback and discards it silently.
      async function compileHook(source,bodyKeys) {
        const src=String(source).trim();
        const expression=/^(?:async\s*)?(?:function\b|\([^)]*\)\s*=>|[a-zA-Z_$][\w$]*\s*=>)/.test(src);
        if (expression) {
          const callback=await new AsyncFunction('return ('+src.replace(/;+\s*$/,'')+'\n);')();
          if (typeof callback!=='function') throw new Error('Invalid processor');
          return callback;
        }
        const fn=new AsyncFunction(...bodyKeys,src);
        return payload=>fn(...bodyKeys.map(key=>payload[key]));
      }
      async function processHook(source,payload,bodyKeys) {
        return (await compileHook(source,bodyKeys))(payload);
      }
      function processedText(result,fallback) {
        return typeof result==='string'?result:typeof result?.output==='string'?result.output:
          typeof result?.content==='string'?result.content:fallback;
      }
      async function prepareRequest(request,reply=standalone=newReply()) {
        let req=copy(request);
        applyPluginMacros(req.messages);
        const context=baseContext(), nominal=Number(context.maxContext ?? context.chatCompletionSettings?.openai_max_context);
        const reserve=Number(req.max_completion_tokens ?? req.max_tokens ?? context.chatCompletionSettings?.openai_max_tokens);
        const promptTokens=Number.isFinite(nominal) && nominal>0
          ? Math.max(0,nominal-(Number.isFinite(reserve) && reserve>0?reserve:0)):undefined;
        let cancelled=false,stopImmediately=false;
        for (const [id,registration] of interceptors) {
          // Some extensions publish their entry on APP_READY, or replace
          // it when their settings change. Resolve that binding for this turn.
          const {name,exports}=registration;
          const hook=typeof exports?.[name]==='function' ? exports[name] :
            Object.prototype.hasOwnProperty.call(window,name) ? window[name] : undefined;
          if (typeof hook!=='function') {
            if (!registration.missing) report('interceptor',id);
            registration.missing=true;
            continue;
          }
          registration.missing=false;
          const chat=(req.messages || []).map(m=>({...m,mes:m.content,is_user:m.role==='user',is_system:m.role==='system'}));
          const before=new Map(chat.map(m=>[m,{content:m.content,user:m.is_user,system:m.is_system}]));
          try {
            await hook(chat,promptTokens,immediate=>{cancelled=true;stopImmediately ||= !!immediate;},req.type || 'normal');
            req.messages=chat.map(m=>{
              const {mes,is_system,is_user,...rest}=m,was=before.get(m);
              if (!rest.role || (was && (was.user!==is_user || was.system!==is_system))) {
                rest.role=is_user?'user':is_system?'system':'assistant';
              }
              if (mes!==undefined && (rest.content===undefined || (was && rest.content===was.content))) rest.content=mes;
              return rest;
            });
          } catch (_) {report('interceptor',id);throw new Error('Interceptor failed');}
          if (stopImmediately) break;
        }
        if (cancelled) throw new Error('Generation aborted');
        if (types.GENERATE_BEFORE_COMBINE_PROMPTS) {
          const payload={chat:req.messages,dryRun:false};
          await events.emit(types.GENERATE_BEFORE_COMBINE_PROMPTS,payload);
          if (Array.isArray(payload.chat)) req.messages=payload.chat;
        }
        if (types.CHAT_COMPLETION_PROMPT_READY) {
          const ready={chat:req.messages,dryRun:false};
          await events.emit(types.CHAT_COMPLETION_PROMPT_READY,ready);
          if (Array.isArray(ready.chat)) req.messages=ready.chat;
        }
        if (types.GENERATE_AFTER_DATA) {
          const data={prompt:req.messages};
          await events.emit(types.GENERATE_AFTER_DATA,data,false);
          if (!Array.isArray(data.prompt)) throw new Error('Expected chat messages in prompt');
          req.messages=data.prompt;
        }
        if (types.CHAT_COMPLETION_SETTINGS_READY) await events.emit(types.CHAT_COMPLETION_SETTINGS_READY,req);
        const legacy=body=>body.functions!=null || body.function_call!=null;
        const disabled=body=>body.tool_choice==='none' || body.function_call==='none';
        const checkFormat=body=>{
          if (legacy(body) && (body.tools!=null || body.tool_choice!=null)) throw new Error('Mixed tool protocols');
        };
        checkFormat(req);
        const nativeNames=new Set((request.tools || request.functions || []).map(t=>t.function?.name || t.name));
        for (const [name,tool] of tools) {
          if (config.toolMode===false || disabled(request) || disabled(req)) break;
          if (nativeNames.has(name)) continue;
          if (typeof tool.shouldRegister==='function' && !(await tool.shouldRegister())) continue;
          const old=legacy(req);
          const declarations=old ? (req.functions ||= []) : (req.tools ||= []);
          if (!declarations.some(t=>(t.function?.name || t.name)===name)) {
            const fn={name,description:String(tool.description || name),parameters:schema(tool.parameters)};
            declarations.push(old ? fn : {type:'function',function:fn});
          }
          reply.tools.set(name,tool);
        }
        const final=processors.FinalRequestProcessing;
        if (final?.enabled && final.script?.trim()) {
          try {
            const payload={request:req,context:baseContext()};
            const result=await processHook(final.script,payload,['request','context']);
            req=result?.request ?? result ?? payload.request;
            if (!req || typeof req!=='object' || !Array.isArray(req.messages)) throw new Error('Invalid request draft');
          } catch (_) {report('request','SPreset');throw new Error('Request processor failed');}
        }
        checkReply(reply);
        checkFormat(req);
        if (disabled(request)) req[legacy(req) ? 'function_call' : 'tool_choice']='none';
        if (disabled(req)) {
          for (const key of ['tools','functions']) {
            if (!Array.isArray(req[key])) continue;
            req[key]=req[key].filter(t=>!reply.tools.has(t.function?.name || t.name));
            if (!req[key].length) delete req[key];
          }
          reply.tools.clear();
        }
        reply.request=req;
        return req;
      }
      const hasOutputProcessor=()=>!!(processors.OutputPreprocessing?.enabled &&
        processors.OutputPreprocessing.script?.trim());
      // Explicit hold means a streaming transform. Only feed it the withheld
      // tail and the new text. Legacy callbacks without hold return a full
      // replacement. A changed upstream prefix invalidates both kinds of state.
      async function renderOutput(reply,raw,results,final,redraw=false) {
        checkReply(reply);
        if (!hasOutputProcessor()) return raw;
        redraw=redraw || !raw.startsWith(reply.raw);
        if (redraw) Object.assign(reply,{raw:'',visible:'',hold:'',state:{},incremental:false});
        const delta=raw.slice(reply.raw.length);
        const buffer=reply.incremental ? reply.hold+delta : raw;
        try {
          reply.render ||= await compileHook(processors.OutputPreprocessing.script,
            ['output','tool_calls','request','context','buffer','final','state','delta','redraw']);
          checkReply(reply);
          const result=await reply.render({buffer,final,state:reply.state,output:raw,delta,redraw,
            tool_calls:results,request:reply.request,context:baseContext()});
          checkReply(reply);
          const value=processedText(result,typeof result?.append==='string'?result.append:
            typeof result?.replace==='string'?result.replace:null);
          if (value===null || (result?.hold!=null && typeof result.hold!=='string')) throw new Error('Invalid output');
          if (result?.state!==undefined) reply.state=result.state;
          reply.hold=typeof result?.hold==='string'?result.hold:'';
          const replace=result?.mode==='replace' || result?.replace===true || typeof result?.replace==='string';
          const append=result?.mode==='append' || result?.append===true || typeof result?.append==='string';
          reply.incremental=append || typeof result?.hold==='string' || (reply.incremental && !replace);
          reply.visible=reply.incremental && !replace ? reply.visible+value : value;
          reply.raw=raw;
          return reply.visible;
        } catch (_) {
          checkReply(reply);
          throw new Error('Output processor failed');
        }
      }
      async function processPartial(reply,delta,redraw) {
        return renderOutput(reply,redraw?delta:reply.raw+delta,[],false,redraw);
      }
      async function processReply(text,calls,nativeNames,reply={...newReply(),request:standalone.request,tools:standalone.tools}) {
        const cfg=processors.OutputPreprocessing || {};
        const handled=[], results=[];
        let output=String(text || '');
        checkReply(reply);
        for (const call of calls) {
          if (nativeNames.includes(call.name)) continue;
          const tool=reply.tools.get(call.name);
          if (!tool) throw new Error('No handler for tool');
          let args;
          try {
            args=JSON.parse(call.arguments || '{}');
            const result=await tool.action(args);
            checkReply(reply);
            const formatted=typeof tool.formatMessage==='function' ? await tool.formatMessage(args) : null;
            checkReply(reply);
            results.push({id:call.id,name:call.name,arguments:call.arguments,args,result,formatted,stealth:tool.stealth===true,
                          type:'function',function:{name:call.name,arguments:call.arguments}});
            handled.push(call.id);
          } catch (_) {checkReply(reply);report('tool','SPreset');throw new Error('Tool failed');}
        }
        const formatter=cfg.toolCallFormatter;
        const visible=results.filter(r=>!r.stealth).map(r=>stringify(r.formatted || r.result)).filter(Boolean);
        const defaultText=[output,...visible].filter(Boolean).join('\n');
        if (results.length && cfg.enabled && cfg.consumeToolCalls && formatter?.enabled && formatter.script?.trim()) {
          try {
            const rendered=await processHook(formatter.script,
              {calls:results,defaultText,tool_calls:results,content:output,output,request:reply.request,context:baseContext()},
              ['tool_calls','content','output','request','context']);
            output=processedText(rendered,null);
            if (output===null) throw new Error('Invalid formatter result');
          } catch (_) {checkReply(reply);report('formatter','SPreset');throw new Error('Formatter failed');}
        } else output=defaultText;
        return {text:await renderOutput(reply,output,results,true),handled};
      }

      function aliases(item) {
        return [item.id,item.name,item.folder,item.manifest?.name,item.manifest?.repositoryAlias]
          .filter(Boolean).map(extensionName).filter(Boolean);
      }
      function extensionName(name) {
        return String(name || '').trim().toLowerCase().replace(/^third-party\//,'').replace(/\.git$/,'');
      }
      const deferredSetup=[];
      async function lifecycle(item,exports,phase) {
        const name=item.manifest?.hooks?.[phase];
        if (typeof name!=='string' || !name) return;
        // Lifecycle functions must be actual exports of this entry module.
        // A window global or a similarly named export in a dependency is not
        // a valid fallback. A hook failure does not unload a working module.
        let timer;
        try {
          if (!item.moduleURL || !own(exports,name) || typeof exports[name]!=='function') throw new Error();
          const result=exports[name]();
          if (result && typeof result.then==='function') {
            const expired=new Promise(resolve=>{timer=setTimeout(()=>resolve(false),5000);});
            const completed=Promise.resolve(result).then(()=>true);
            if (!await Promise.race([completed,expired])) {report('lifecycleTimeout',item.id);return;}
          }
          post({type:'eventReceipt',event:'extension_'+phase,listeners:1,failed:0});
        } catch (_) {report('lifecycle',item.id);}
        finally {if (timer!==undefined) clearTimeout(timer);}
      }
      async function setup(item,exports) {
        if (config.rewinding || !item.lifecycleID || !item.moduleURL) return true;
        try {
          const events=await call({type:'claimLifecycle',pluginID:item.id,revision:item.lifecycleID});
          if (!Array.isArray(events)) throw new Error();
          for (const event of events) {
            if (['install','update','enable'].includes(event)) await lifecycle(item,exports,event);
          }
          return true;
        } catch (_) {report('lifecycleStale',item.id);return false;}
      }
      async function resumeSetup() {
        // A proposal must not consume one-off installation events. A reused
        // page can claim them once it returns to the committed conversation.
        for (const pair of deferredSetup.splice(0)) await setup(...pair);
      }
      async function loadLibrary(item) {
        // Only a locally reviewed bundle has this typed descriptor. Neither
        // a remote manifest nor a raw task can opt itself into the first pass.
        const {name,style,symbol}=item.library || {};
        const valid=key=>typeof key==='string' && /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(key) &&
          !['__proto__','prototype','constructor','then'].includes(key);
        if(!item.moduleURL || !valid(name) || name==='default' || name==='initLibraryShims')
          throw new Error('Invalid shared library');
        let value;
        if(style==='classic') {
          if(!valid(symbol))throw new Error('Missing symbol');
          const before=window[symbol];
          await new Promise((resolve,reject)=>{
            const tag=document.createElement('script');
            tag.async=false;
            tag.src=item.moduleURL;
            tag.onload=()=>{tag.remove();resolve();};
            tag.onerror=()=>{tag.remove();reject(new Error('Library not loaded'));};
            document.head.appendChild(tag);
          });
          value=window[symbol];
          if(value===before)throw new Error('Missing global');
        } else {
          const module=await import(item.moduleURL);
          if(style==='defaultExport')value=module.default;
          else if(style==='namedExport' && valid(symbol) && own(module,symbol))value=module[symbol];
          else if(style==='namespace' && Object.keys(module).length)value=module;
        }
        if(value==null)throw new Error('Missing library export');
        // A custom name lives on the shared object only. Platform globals
        // cannot be selected as destinations for an arbitrary module export.
        if(knownLibraries.has(name)) {
          const alias=libraryAliases[name] || name;
          if(window[alias]!==value)window[alias]=value;
          if(name==='jQuery')window.$=value;
        }
        libraries[name]=value;
        if(!own(window.__stLibModule,name))
          Object.defineProperty(window.__stLibModule,name,{enumerable:true,get:()=>resolveLibrary(name)});
        for(const alias of aliases(item))installed.set(alias,item);
        post({type:'libraryLoaded',pluginID:item.id});
      }
      async function load(item) {
        const batch={source:String(item.name || item.id || ''),keys:[],macros:[]};
        let completed=false;
        registrationBatch=batch;
        try {
          if (item.library) {
            await loadLibrary(item);
            completed=true;
            return;
          }
          if (item.missingAssets) report('asset',item.id);
          if (item.workerPaths?.length) workerPackages.add(item);
          const exports=item.moduleURL ? await import(item.moduleURL) : await execute(item,item.source);
          if (!item.helper && item.scope!=='card') {
            if (item.lifecycleID && !config.rewinding) {
              if (config.deferSetup) deferredSetup.push([item,exports]);
              else if (!await setup(item,exports)) return;
            }
            for (const alias of aliases(item)) installed.set(alias,item);
            await lifecycle(item,exports,'activate');
          }
          const name=item.manifest?.interceptor;
          if (name) interceptors.set(item.id,{name,exports,missing:false});
          completed=true;
        } catch (_) {report(item.library?'library':'load',item.id);}
        finally {
          registrationBatch=null;
          if (!completed) discardWorkerURLs(item);
          // A partially evaluated extension must not displace the command
          // that was available before loading it.
          if(!completed)for(const row of batch.macros.reverse()) {
            if((macroDefs.get(row.key) || null)!==(row.def || null))continue;
            if(row.previous)macroDefs.set(row.key,row.previous);
            else macroDefs.delete(row.key);
          }
          if(!completed)for(const row of batch.keys.reverse()) {
            if(commands[row.key]!==row.command)continue;
            if(row.previous)commands[row.key]=row.previous;
            else delete commands[row.key];
          }
        }
      }
      let startup,extrasAnnounced=false;
      async function announceExtras() {
        if (!extras || extrasAnnounced) return;
        extrasAnnounced=true;
        await events.emit(types.EXTRAS_CONNECTED,extrasModules);
      }
      function boot() {
        if (!startup) startup=Promise.resolve().then(start).then(announceExtras);
        return startup;
      }
      async function start() {
        const queue=items.filter(item=>{
          if (item.disabled) return false;
          const required=item.manifest?.requires;
          if (!Array.isArray(required) || required.every(name=>extrasModules.includes(name))) return true;
          post({type:'runtimeIssue',kind:'dependency',reason:'extras',pluginID:item.id});
          return false;
        }).sort((a,b)=>Number(!!b.library)-Number(!!a.library) ||
            (a.manifest?.loadingOrder || 0)-(b.manifest?.loadingOrder || 0));
        while(queue.length) {
          const idx=queue.findIndex(item=>(item.manifest?.dependencies||[]).every(name=>installed.has(extensionName(name))));
          if (idx<0) {
            for (const item of queue) report('dependency',item.id);
            break;
          }
          await load(queue.splice(idx,1)[0]);
        }
        initLibraryShims();
        installPanelAPI();
        if (config.toolMode!==false) for(const [id,definition] of Object.entries(config.bindings || {})) await bootTool(id,definition);
        if (config.automatic === false) return;
        for(const ref of refs) {
          const t=ref.task;
          if (!t.autoRuns || !t.commands) continue;
          if (t.helper || t.presetStart || ['chat_changed','plugin_init','app_ready'].includes(t.triggerTiming)) {
            try {await runTask(t.id,ref.scope,false);} catch(_){report('load',t.id);}
          }
        }
      }
      async function runDue(entries,turnID) {
        if (config.automatic === false) return;
        for (const item of entries || []) {
          const ref=find(item.id,item.scope);
          if (!ref || ref.task.helper || !ref.task.autoRuns || ref.task.disabled || !ref.task.autoEnabled) continue;
          const key=contextKey(item.scope,item.id);
          if (turnID && completed.get(key)===turnID) continue;
          completed.set(key,turnID);
          try {await runTask(item.id,item.scope,false);}
          catch (_) {report('task',item.id);}
        }
      }
      if (config.manual || !items.length) installPanelAPI();
      const runtime={boot,runTask,runDue,execute,prepareRequest,newReply,processPartial,processReply,hasRequestWork,hasOutputProcessor,resetTaskOutputs,
        drainWrites,stagePending,lockPending,resumeSetup,announceExtras,refreshHostBindings,
        beginGroupGeneration,endGroupGeneration,beginHostGeneration,completeHostGeneration,receiveSharedPersonas,
        beginHostTransfer,endHostTransfer,recordHostStatus,
        selectedItem:id=>items.find(item=>item.id===id) || find(id)?.task || {id,scope:'preset'},
        toolNames:()=>config.toolMode===false?[]:Array.from(tools.keys()),
        refresh:(catalogSnapshot,snapshot,persona)=>{
          refreshVariables('chat');
          refreshVariables('global');
          refreshHostBindings('online_status');
          window.__yjReceiveMetadata(snapshot);
          powerUser.persona_description=persona ?? catalogSnapshot?.personaDescription ?? powerUser.persona_description;
          if (!catalogSnapshot || !Array.isArray(catalogSnapshot.names)) return;
          applyCatalog(catalogSnapshot);
          if (Array.isArray(catalogSnapshot.nativeRegexes)) {
            nativeRegexes=copy(catalogSnapshot.nativeRegexes);
            revision=catalogSnapshot.regexRevision;
          }
        }};
      window.__yjRuntime=runtime;
      return runtime;
    };
    """#
}
