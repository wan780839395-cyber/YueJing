import CoreFoundation
import Foundation
import ReaderDomain

/// An extension can edit only the active preset's visible prompt group
/// and its associated prompt controller settings.
/// Saving a different preset or creating a new one requires the native editor.
struct StoryTavernPresetWrite {
    static let committed = #"{"saved":true,"pending":false}"#
    static let deferred = #"{"saved":false,"pending":true}"#
    static let failure = "当前预设已变化或无法保存。请重新打开后核对条目。"
    let order: [[String: Any]]
    let prompts: [[String: Any]]
    let extensionChanges: [String: Any]?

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
        guard input["extensionChanges"] == nil || input["extensionChanges"] is [String: Any] else { return nil }
        self.extensionChanges = input["extensionChanges"] as? [String: Any]
        self.order = order
        self.prompts = prompts
    }

    @MainActor
    static func applying(to original: StoryPresetVersion, order: [[String: Any]], prompts: [[String: Any]],
                         extensionChanges: Any? = nil) throws -> StoryPresetVersion {
        var next = original
        if let extensionChanges {
            guard let changes = extensionChanges as? [String: Any] else { throw StoryPresetStorageError.protectedExtensionEdit }
            try next.applyPromptExtensionChanges(changes)
        }
        next.entries = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: original.entries, order: order, prompts: prompts
        ).entries
        return next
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

    private static func mergedMetadataJSON(incoming: Data, onto baseline: Data) -> Data? {
        guard var baseObj = (try? JSONSerialization.jsonObject(with: baseline)) as? [String: Any],
              let nextObj = (try? JSONSerialization.jsonObject(with: incoming)) as? [String: Any] else { return nil }
        for (key, value) in nextObj {
            if let nextDict = value as? [String: Any], var existingDict = baseObj[key] as? [String: Any] {
                for (subKey, subVal) in nextDict { existingDict[subKey] = subVal }
                baseObj[key] = existingDict
            } else {
                baseObj[key] = value
            }
        }
        guard JSONSerialization.isValidJSONObject(baseObj) else { return nil }
        return try? JSONSerialization.data(withJSONObject: baseObj, options: [.sortedKeys])
    }

    func save(_ message: [String: Any], sessionID: UUID, service: LibraryService?,
              workspace: StoryTavernHookWorkspace? = nil) async -> (saved: Bool, json: String) {
        @MainActor func reply(_ saved: Bool) -> (Bool, String) {
            (saved, StoryTavernBrowserRuntime.payload(["saved": saved, "metadata": projection] as [String: Any]))
        }
        guard !Task.isCancelled, let raw = message["json"] as? String else { return reply(false) }
        let incomingData = Data(raw.utf8)
        let token = message["revision"] as? String
        let tokenMatches = token == revision
        if !tokenMatches || snapshot == nil {
            await refresh(service: service, sessionID: sessionID, workspace: workspace)
        }
        guard !Task.isCancelled, let expected = snapshot, expected.sessionID == sessionID else { return reply(false) }
        let payloadToWrite: Data = tokenMatches
            ? incomingData
            : (Self.mergedMetadataJSON(incoming: incomingData, onto: expected.json) ?? incomingData)
        do {
            let updated: StoryTavernChatMetadata
            if let workspace {
                guard workspace.sessionID == sessionID, !workspace.isSealed else { return reply(false) }
                updated = try workspace.saveMetadata(payloadToWrite, replacing: expected)
            } else {
                guard let service else { return reply(false) }
                updated = try await service.store.saveStoryTavernMetadata(payloadToWrite, replacing: expected)
            }
            guard !Task.isCancelled else { return reply(false) }
            if replace(updated), workspace == nil { publish(updated) }
            return reply(true)
        } catch {
            // Retry once against the latest persisted metadata so concurrent console saves
            // (e.g. preset deep-think processor + another script's metadata write) never silently roll back.
            await refresh(service: service, sessionID: sessionID, workspace: workspace)
            guard !Task.isCancelled, let latest = snapshot, latest.sessionID == sessionID,
                  let merged = Self.mergedMetadataJSON(incoming: incomingData, onto: latest.json) else {
                return reply(false)
            }
            do {
                let updated: StoryTavernChatMetadata
                if let workspace {
                    guard workspace.sessionID == sessionID, !workspace.isSealed else { return reply(false) }
                    updated = try workspace.saveMetadata(merged, replacing: latest)
                } else {
                    guard let service else { return reply(false) }
                    updated = try await service.store.saveStoryTavernMetadata(merged, replacing: latest)
                }
                guard !Task.isCancelled else { return reply(false) }
                if replace(updated), workspace == nil { publish(updated) }
                return reply(true)
            } catch {
                return reply(false)
            }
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
        if StoryTavernOpenPermissions.isEnabled() {
            guard !Task.isCancelled, current() else { return nil }
            let token = UUID().uuidString
            reviewed[token] = target
            return token
        }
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
        await confirm(title: "核对讲者主书", message: review.message, sessionID: sessionID,
                      kind: .speakerBook, action: "仅在本局绑定")
    }

    func confirmDeletion(_ review: StoryPluginWorldbookDeletion, sessionID: UUID) async -> Bool {
        await confirm(title: "删除整本世界书？", message: review.message, sessionID: sessionID,
                      kind: .worldbookDeletion, action: "删除本局这本书")
    }

    func confirmImport(_ notice: StoryPluginContentImport.Notice, session: StorySession) async -> Bool {
        let message = "本局 \(session.bookTitle) · \(session.characterName)\n\n" + notice.message
        return await confirm(title: notice.title, message: message, sessionID: session.id,
                             kind: .contentImport, action: notice.action)
    }

    private func confirm(title: String, message: String, sessionID: UUID,
                         kind: StoryHostPopupRequest.Kind, action: String) async -> Bool {
        if StoryTavernOpenPermissions.isEnabled() {
            return !Task.isCancelled
        }
        let request = UUID()
        waiting.insert(request)
        let accepted: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: request, sessionID: sessionID, presentWhenInteractive: true,
                    title: title, message: message, kind: kind,
                    defaultInput: "", okTitle: action, cancelTitle: kind == .contentImport ? "取消" : "不修改"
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

    /// Capture the actual bindings serialized for this document. Never infer
    /// ownership from the latest settings, display name or an unscoped ID.
    @MainActor final class ScriptSources {
        typealias Issue = StoryRequestDiagnostic.ScriptIssue
        var plugins: [(id: String, card: Bool)] = []
        var tasks: [(id: String, scope: String)] = []
        var manual = false

        func issue(_ operation: Issue.Operation, fields: [String: Any]) -> Issue {
            let id = fields["pluginID"] as? String
            let scope = fields["scope"] as? String
            var source = Issue.Source.unknown
            var position: Int?
            if scope == "processor", id == "SPreset" {
                source = .preset
            } else if manual && scope == "manual" {
                source = .manual
            } else if let id, scope == "plugin" {
                let matches = plugins.filter { $0.id == id }
                if matches.count == 1, let match = matches.first {
                    source = match.card ? .card : .plugin
                    position = plugins.filter { $0.card == match.card }.firstIndex { $0.id == id }.map { $0 + 1 }
                }
            } else if let id, let scope, ["preset", "character", "global"].contains(scope) {
                let group = tasks.filter { $0.scope == scope }
                let matches = group.indices.filter { group[$0].id == id }
                if matches.count == 1, let index = matches.first {
                    source = scope == "preset" ? .presetTask : scope == "character" ? .characterTask : .globalTask
                    position = index + 1
                }
            }
            let reason = (fields["cause"] as? String).flatMap(Issue.Reason.init(rawValue:))
            let event = (fields["event"] as? String).flatMap(Issue.Event.init(rawValue:))
            let write = [.metadata, .state, .pendingExtra, .messageState].contains(operation)
            return .init(operation, source: source, position: position, reason: reason ?? (write ? .rejected : .exception),
                         event: operation == .event ? event : nil)
        }
    }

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
        return #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob: yuejing-st:; worker-src blob:; frame-src about: blob: data: yuejing-st:; style-src 'unsafe-inline' blob: yuejing-st:; img-src data: blob: yuejing-st:; font-src data: blob: yuejing-st:; media-src data: blob:; connect-src 'none'; form-action 'none'; base-uri 'none'">"#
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
            "inactivePresetSamplers": StoryPresetVersion.inactivePresetSamplers,
            "builtinScripts": StoryTavernFrameLibrary.scriptAddresses,
            "chatAlias": state[StoryTavernCharacterReview.titleKey]?["name"] as? String ?? "",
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
    private static let chatBookKey = StoryTavernScriptState.chatBookKey
    private static let localBookKey = StoryTavernScriptState.localBookKey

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
            if preset.presetRegexAuthorization != false { output["presetRegexOwner"] = preset.summary.id }
            output["presetRegexes"] = StoryTavernRegexBridge.imported(preset.activePresetRegexRules, scope: "preset")
            if let native {
                let regex = StoryTavernRegexBridge(records: native, sessionID: sessionID)
                let globalRegex = StoryTavernRegexBridge(records: native, sessionID: sessionID, scope: .global)
                output["nativeRegexes"] = regex.rows
                output["regexRevision"] = regex.revision
                output["globalRegexRevision"] = globalRegex.revision
            }
        }
        if let service, let summaries = try? await service.store.storyPresets(), !summaries.isEmpty {
            output["presetNames"] = summaries.map(\.name)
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

    @MainActor static func deletionReview(
        _ request: [String: Any], service: LibraryService, session: StorySession
    ) async throws -> StoryPluginWorldbookDeletion {
        guard Set(request.keys).isSubset(of: ["type", "callId", "pageID", "session", "name"]),
              let name = request["name"] as? String,
              request["session"] as? String == session.id.uuidString else { throw ConfigurationError.unavailable }
        let rows = try await visibleBooks(service, sessionID: session.id, session: session)
        try Task.checkCancellation()
        let bridge = bookBridge(rows: rows, sessionID: session.id, workspace: nil)
        return try StoryPluginWorldbookDeletion(bridge: bridge, session: session, name: name)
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

    static func issue(_ kind: String?, reason: String? = nil) -> String {
        if kind == "load", let reason,
           ["missingLodash", "missingPopper", "missingHighlight"].contains(reason) {
            return issue(reason)
        }
        return switch kind {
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
        case "missingLodash": "此页面没有找到内置 lodash 的全局变量 _。请重新打开面板。若启用了自选库，请核对它的导出名和加载顺序。"
        case "missingPopper": "此页面没有找到内置 Popper。请重新打开面板，并核对是否有同名自选库覆盖。"
        case "missingHighlight": "此页面没有找到内置代码高亮组件 hljs。请重新打开面板，并核对是否有同名自选库覆盖。"
        case "load": "扩展入口或任务脚本加载失败"
        case "task": "请核对执行入口与依赖，再重新打开面板。"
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
        case "pendingExtra": "本次发言的附加字段未能暂存，请核对写入该消息的脚本。"
        case "messageText": "不能把已有消息改成空白。这组修改未保存，请保留原文或填写新内容。"
        case "hearing": "该幕包含当前成员未亲历的消息，脚本不能改写原话或消息变量。"
        case "metadata": "聊天扩展数据未保存，可能已被其他页面修改。请核对当前内容后再操作。"
        case "storage": "插件设置未保存。可能有其他页面改了同一项，或存储不可用。已保留原数据，请重新打开后核对。"
        case "pendingText": "待发送内容仅能在生成前修改，且不能清空。"
        case "rewind": "重抽时历史消息、预设和正则只读。请在剧场或工坊单独编辑。"
        default: "宿主任务执行失败"
        }
    }

    @MainActor static func recordEvent(_ dict: [String: Any], sessionID: UUID, issue: StoryRequestDiagnostic.ScriptIssue? = nil) {
        guard let fired = dict["listeners"] as? Int, fired > 0,
              let failed = dict["failed"] as? Int, (0...fired).contains(failed) else { return }
        let event = dict["event"] as? String ?? ""
        let phase: StoryPluginExecutionEntry.Phase
        let label: String
        switch event {
        case "extension_settings_loaded", "settings_loaded", "app_initialized", "app_ready", "chat_changed",
             "preset_changed", "oai_preset_changed_after", "settings_updated",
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
        let speaker = issue?.source == .plugin ? dict["pluginID"] as? String : nil
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: speaker.map { StoryPluginExecutionEntry.browserKey(for: $0) } ?? "host-event",
            pluginName: "宿主事件",
            phase: phase, engine: .wkWebViewHost, status: failed > 0 ? .failed : .effective,
            detailSummary: "\(label) · 已完成 \(fired - failed) 个回调，失败 \(failed) 个", scriptIssue: issue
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
        guard !task.disabled, !automatic || task.automaticModelCallsAllowed else {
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
    window.__yjInstall = function(config, tasks, items, post, call, independentChat) {
      'use strict';
      const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
      const helper = window.TavernHelper;
      // A panel may attach classic scripts programmatically. Match the same
      // exact unversioned URLs as HTML, without changing fetch, requests
      // with an integrity hash, modules, worker URLs or any other scripts.
      const scriptPrototype=window.HTMLScriptElement?.prototype;
      const srcProperty=scriptPrototype && Object.getOwnPropertyDescriptor(scriptPrototype,'src');
      if (config.builtinScripts && srcProperty?.configurable && srcProperty.set) {
        const embedded=new Map(Object.entries(config.builtinScripts));
        Object.defineProperty(scriptPrototype,'src',{...srcProperty,set(value){
          const local=typeof value==='string' && embedded.get(value);
          const classic=local && ['', 'text/javascript', 'application/javascript'].includes(this.type.trim().toLowerCase());
          const selected=classic && !this.hasAttribute('integrity')
            ? (window.__yjLocalClassicURL?.(local) ?? local) : value;
          srcProperty.set.call(this,selected);
        }});
      }
      const getContext = window.SillyTavern.getContext.bind(window.SillyTavern);
      // Present rich dialogs in the visible WebView. When only the background
      // page exists, ordinary prompts still use the session's native queue.
      let panelPresented=!!config.manual, panelEpoch=0;
      const onPanelDismiss=new Set();
      function setPanelPresented(value) {
        if(panelPresented!==!!value)panelEpoch++;
        panelPresented=!!value;
        if(!panelPresented)for(const close of [...onPanelDismiss])close();
      }
      window.addEventListener?.('pagehide',()=>setPanelPresented(false));
      const contextExtras = Object.create(null);
      const ctx = getContext(), events = ctx.eventSource, types = ctx.event_types || {};
      // The installer projects named ES imports to lexical bindings. Refresh
      // those imports from module getters, without searching script bodies
      // for references or passing a host object into extension callbacks.
      const bindingListeners=new Map(['this_chid','name1','name2','user_avatar','is_group_generating','online_status',
        'streamingProcessor','is_send_press','isChatSaving','shouldWIAddPrompt'].map(key=>[key,new Set()]));
      const refreshingBindings=new Set();
      const scriptBindings=new Map(), moduleBindings=new Map();
      function beginBindings(key) {
        scriptBindings.get(key)?.close();
        const stops=new Set();
        const bindings={
          active:()=>scriptBindings.get(key)===bindings,
          stops,
          close() {
            if(!bindings.active())return;
            scriptBindings.delete(key);
            for(const stop of stops)stop();
            stops.clear();
          }
        };
        scriptBindings.set(key,bindings);
        return bindings;
      }
      function watchHostValue(key,read,digest) {
        const listeners=bindingListeners.get(key);
        if (!listeners || typeof read!=='function') return;
        const bindings=moduleBindings.get(digest);
        if(bindings && !bindings.active())return;
        listeners.add(read);
        const stop=()=>listeners.delete(read);
        bindings?.stops.add(stop);
        return stop;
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
      const report = (kind, id, details) => post({type:'runtimeIssue', kind, pluginID:String(id || 'host'),...details});
      // Never bridge exception text, a stack, a custom event name or a script
      // body. Only callbacks bound by this page have a verifiable owner.
      const listenerOwners=new WeakMap(), requestInputs=new WeakMap();
      function failureReason(error) {
        try {
          switch(error?.name) {
            case 'ReferenceError':return 'reference';
            case 'TypeError':return 'type';
            case 'SyntaxError':return 'syntax';
          }
        } catch (_) {}
        return 'exception';
      }
      function scriptOwner(item) {
        if(!item?.id)return {};
        if(item.manual)return {scope:'manual'};
        return {pluginID:item.id,scope:item.commands ? (item.scope || 'preset') : 'plugin'};
      }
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
      // Both page types project the same live tasks. Keep preferences stored
      // alongside them, and never persist task bodies or native profiles.
      if(config.hostPreferences) {
        const {presetName,tasksEnabled,profiles}=config.hostPreferences;
        const presetTasks={[presetName]:tasks};
        settings.LittleWhiteBox={...settings.LittleWhiteBox,tasksEnabled,presetTasks};
        settings.xiaobai_ext={...settings.xiaobai_ext,tasksEnabled,presetTasks,scheduledTasks:tasks};
        settings.connectionManager={enabled:true,...settings.connectionManager,profiles};
      }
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
      let refreshPanelNotices, discardSwipePreview;
      let checkpoint={revision:'',data:{}},queuedMetadata=null,metadataWrite=null,metadataEpoch=0;
      function decodeMetadata(raw) {
        if (typeof raw?.revision!=='string' || typeof raw.json!=='string') return null;
        const data=JSON.parse(raw.json);
        return dictionary(data)?{revision:raw.revision,data:customMetadata(data)}:null;
      }
      let refreshBranchTags;
      const showMetadata=data=>{
        showValues(metadata,data,reservedMetadata);
        refreshPanelNotices?.();
        refreshBranchTags?.(data);
        refreshHostBindings('shouldWIAddPrompt');
      };
      window.__yjReceiveMetadata=(raw,onConflict)=>{
        if (!raw) return;
        // A mutation of the retained JS object does not change the native
        // revision. At confirmation compare it with the last drained proposal.
        const same=raw.revision===checkpoint.revision;
        if (same && !onConflict) return;
        const incoming=same ? checkpoint : decodeMetadata(raw);
        if (!incoming) return;
        let draft;
        try {draft=readMetadata();} catch (_) {}
        const stale=!sameJSON(draft,checkpoint.data) && (same || !sameJSON(draft,incoming.data));
        if (same && !stale) return;
        metadataEpoch++;
        metadataWrite=null;
        queuedMetadata=null;
        checkpoint=incoming;
        showMetadata(incoming.data);
        if (stale) {
          report('metadata','host',{cause:'changed'});
          onConflict?.('metadata');
        }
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
            if (!readOnlyHistory && !readOnlyMessage(pendingRow)) {
              try {
                if (!sameJSON(pendingExtraBase,pendingRow.extra)) await stagePendingExtra(pendingRow);
              } catch (_) { report('pendingExtra','message'); }
            }
          }
        }
        while (queuedChatSave || metadataWrite || pendingMessages.size || presetWrite || preferenceWrites.size || savePending) {
          const writes=[...pendingMessages.values()].map(write=>write.done).concat([...preferenceWrites]);
          // A debounced save posts on the next microtask. Only the native
          // receipt belongs to this drain, not arbitrary extension callbacks.
          if(savePending)writes.push(Promise.resolve());
          if(presetWrite)writes.push(presetWrite);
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
      let pendingRow=null,pendingEditable=false,pendingExtraBase;
      async function stagePendingExtra(row) {
        // ST scripts also store per-input data outside the variables object.
        // Pin it to this proposal, never to a chat index or the previous swipe.
        if (!dictionary(row.extra)) throw new TypeError();
        const json=JSON.stringify(row.extra);
        const receipt=await call({type:'savePendingExtra',turn_id:row.turn_id,
          previous:JSON.stringify(pendingExtraBase),json});
        if (!receipt?.saved || row!==pendingRow) throw new Error();
        pendingExtraBase=JSON.parse(json);
      }
      const pendingUser=row=>!!pendingRow && row===pendingRow;
      const messageScope = o => (typeof o==='string' ? o : o?.type)==='message';
      const messageKey = row => row?.turn_id && !row.is_system && row.sequence!==0
        ? String(row.turn_id) + (row.is_user?':user':':assistant') : null;
      const messageByKey = key => key ? (getContext().chat || []).find(row=>messageKey(row)===key) : undefined;
      function messageIndex(opts,count) {
        const raw=opts?.message_id ?? opts?.id ?? 'latest';
        const token=String(raw).trim().toLowerCase();
        if (token==='latest' || token==='last') return count-1;
        if (!/^-?\d+$/.test(token)) return undefined;
        const id=Number(token);
        return Number.isSafeInteger(id) ? (id<0 ? count+id : id) : undefined;
      }
      function messageAt(opts) {
        const rows=getContext().chat || [];
        const index=messageIndex(opts,rows.length);
        return index==null ? undefined : rows[index];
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
        write.done=call({type:'replaceMessageVariables',turn_id:String(row.turn_id),is_user:!!row.is_user,swipe_id:write.swipe,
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
      function noteDeliveredText(row,text,index) {
        const candidate=transcriptBase[index];
        const before=candidate?.row===row?candidate:transcriptBase.find(base=>base.row===row);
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
      // Match the store's CharacterSet.whitespacesAndNewlines. JS trim
      // instead removes a BOM and misses next-line and zero-width space.
      const hasMessageText=value=>/[^\p{White_Space}\u200B]/u.test(value);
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
        if(typeof text!=='string' || (!hasMessageText(text) && text!==base?.text) || typeof name!=='string' || !name.trim() ||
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
            const slot=row.swipe_info?.[base.swipe];
            if(dictionary(slot))slot.extra=copy(base.extra);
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
            const slot=live.swipe_info?.[tip.swipe];
            if(dictionary(slot))slot.extra=copy(live.extra || {});
            return bindMessage(live);
          }
          return bindMessage(value);
        });
        chat.length=0;
        for (const row of next) chat.push(row);
        discardSwipePreview?.();
        captureTranscript();
        window.__yjSyncChatDOM?.(chat);
      };
      for (const row of getContext().chat || []) bindMessage(row);
      captureTranscript();
      function lockPending() {pendingEditable=false;}
      function requirePendingText(row,value) {
        // The pending workspace uses Character.isWhitespace.
        if (!pendingEditable || row!==pendingRow || messageByKey(messageKey(row))!==row ||
            typeof value!=='string' || !/\P{White_Space}/u.test(value)) {
          report('pendingText','message');
          throw new Error('Pending input is read-only or empty');
        }
      }
      function stagePending(incoming,editable,onConflict) {
        pendingEditable=!!editable;
        if (!incoming?.turn_id || !incoming.is_user || incoming.is_system || !incoming.sequence) {
          pendingRow=null;
          pendingExtraBase=undefined;
          return -1;
        }
        const chat=getContext().chat;
        const existing=messageByKey(messageKey(incoming));
        if (existing && existing===pendingRow && existing.mes===incoming.mes && readOnlyMessage(existing)===readOnlyMessage(incoming)) {
          // A delayed timer can edit the page's object in place while the
          // player is reviewing the proposal. Don't import it into the next
          // phase as if the player had previewed that change.
          if (!editable && !readOnlyHistory && !readOnlyMessage(existing)) {
            const extra=incoming.extra || {};
            if (!sameJSON(existing.extra,extra)) {
              if (!sameJSON(existing.extra,pendingExtraBase)) {
                report('pendingExtra','message',{cause:'changed'});
                onConflict?.('pendingExtra');
              }
              existing.extra=copy(extra);
            }
            pendingExtraBase=copy(extra);
          }
          if (!pendingMessages.has(messageKey(existing)) && !sameJSON(existing.data,incoming.data || {})) {
            existing.data=messageData(incoming);
            messageBases.set(existing,messageData(incoming));
          }
          return chat.indexOf(existing);
        }
        const id=existing?chat.indexOf(existing):chat.length;
        const row=pendingRow=bindMessage({...incoming,id,message_id:id});
        pendingExtraBase=copy(row.extra);
        let text=String(row.mes ?? row.message ?? '');
        const set=value=>{
          if (value===text) return;
          if (readOnlyMessage(row)) {report('hearing','message');return;}
          requirePendingText(row,value);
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
          if (!row || readOnlyMessage(row) || readOnlyMessage(edit) || (edit.swipe_id ?? 0)!==row.swipe_id) continue;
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
          const original=message ? messageAt(opts) : null;
          if (message && readOnlyMessage(original)) {report('hearing','message');return vars;}
          const key=messageKey(original), swipe=original?.swipe_id;
          const snapshot=message ? JSON.stringify(vars) : '';
          const res = fn(vars);
          const finish = v => {
            const values=v && typeof v==='object'?v:vars;
            if (!message) return replaceVariables(values,opts);
            const live=messageByKey(key);
            if (!live || readOnlyMessage(live)) return {};
            if (live.swipe_id!==swipe || JSON.stringify(messageData(live))!==snapshot) throw new Error('Message variables changed');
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
          const path=variablePath(vars,key);
          let row=vars,tail=path.pop();
          for (const part of path) {
            // A chat or global name can literally contain dots. Preserve a
            // scalar already stored under its prefix, just as native macros do.
            if (own(row,part) && row[part]!=null && typeof row[part]!=='object' &&
                !messageScope(opts) && rowFor(opts)===undefined) {
              row=vars;tail=String(key);break;
            }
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
      function variableSum(before,value) {
        if(Array.isArray(before))return [...before,value];
        if(typeof before==='string' && before.trimStart().startsWith('[')){
          let list;
          try{list=JSON.parse(before);}catch(_){}
          if(Array.isArray(list)){list.push(value);return list;}
        }
        const current=Number(before),increment=Number(value);
        if(Number.isFinite(current) && Number.isFinite(increment))return current+increment;
        // Slash commands may read the stored string, modules get a typed value.
        const prefix=Number.isFinite(current) && String(before).trim()!==''?current:before;
        return String(prefix||'')+String(value);
      }
      function variableScope(type) {
        const get=(key,args)=>typedVariable(type,key,args);
        const set=(key,value,args)=>args?.index===undefined ? unscoped.setVariable(key,value,{type}) :
          setTypedVariable(type,key,value,args);
        const add=(key,value)=>{
          const next=variableSum(get(key),value);
          if(Array.isArray(next)){set(key,JSON.stringify(next));return next;}
          return set(key,next);
        };
        const inc=key=>add(key,1),dec=key=>add(key,-1);
        const del=key=>unscoped.deleteVariable(key,{type}).delete_occurred;
        const has=key=>!!usableKey(key) && unscoped.getVariable(key,{type})!==undefined;
        return {get,set,add,has,inc,dec,del,increment:inc,decrement:dec,delete:del};
      }
      const variables={local:variableScope('chat'),global:variableScope('global')};
      // Native pages share a single registry across the context, imported
      // modules and helper globals. A standalone emitter owns its own table.
      const nativeEventHost=!!events.__yjBusMode;
      function canonicalEventName(value) {
        const name=value==null?'':String(value);
        if(name==='chat_changed')return 'chat_id_changed';
        if(name==='generation_after_commands')return 'GENERATION_AFTER_COMMANDS';
        return name;
      }
      function EventEmitter(replay=[]) {
        installEmitter(this,replay,null);
      }
      function installEmitter(source,replay,mode) {
        const table=source.events ||= Object.create(null);
        const entries=new Map(), cached=new Map(), replayNames=new Set(replay);
        const trusted=mode?new Set(Object.values(types)):null;
        const startup=name=>name==='app_ready' || name==='app_initialized';
        const replayable=name=>replayNames.has(name) && (!mode || startup(name));
        const keyOf=mode?canonicalEventName:value=>value==null?'':String(value);
        const relayName=key=>key==='chat_id_changed'?'chat_changed':
          key==='GENERATION_AFTER_COMMANDS'?'generation_after_commands':key;
        const trace=(key,count,failed,details)=>{
          if(!mode || !count || key==='stream_token_received')return;
          post({type:'eventReceipt',event:trusted.has(key)?relayName(key):'custom',listeners:count,failed,...details});
        };
        const failure=(fn,error)=>({...listenerOwners.get(fn),cause:failureReason(error)});
        function subscribe(name,handler,placement) {
          const key=keyOf(name);
          if(!key || typeof handler!=='function')return noop;
          const list=table[key] ||= [];
          if(!entries.has(key))entries.set(key,new Set());
          const group=entries.get(key);
          const reorder=placement==='first' || placement==='last';
          if(reorder || mode) {
            const active=[...group].find(row=>row.fn===handler &&
              (reorder || row.once===(placement==='once')));
            if(active) {
              if(reorder) {
                const index=list.indexOf(active.invoke);
                if(index!==-1)list.splice(index,1);
                if(placement==='first')list.unshift(active.invoke);else list.push(active.invoke);
              }
              return active.stop;
            }
          }
          const item={fn:handler,once:placement==='once',invoke:handler};
          function stop() {
            if(!group.delete(item))return;
            const index=list.indexOf(item.invoke);
            if(index!==-1)list.splice(index,1);
            if(!group.size && entries.get(key)===group)entries.delete(key);
          }
          item.stop=stop.stop=stop.unsubscribe=stop;
          Object.defineProperty(stop,'active',{get:()=>group.has(item)});
          if(item.once) {
            let called=false;
            item.invoke=function(...args) {
              if(called)return;
              called=true;
              stop();
              return handler.apply(source,args);
            };
            item.invoke.listener=handler;
            if(listenerOwners.has(handler))listenerOwners.set(item.invoke,listenerOwners.get(handler));
          }
          group.add(item);
          if(placement==='first')list.unshift(item.invoke);else list.push(item.invoke);
          if(replayable(key) && cached.has(key)) {
            const failed=error=>trace(key,1,1,failure(item.invoke,error));
            try {Promise.resolve(item.invoke.apply(source,cached.get(key))).catch(failed);}
            catch (error) {failed(error);}
          }
          return stop;
        }
        function remove(name,handler,firstOnly=false) {
          const key=keyOf(name), group=entries.get(key);
          if(!group)return;
          if(handler!=null && typeof handler!=='function')return;
          for(const entry of [...group]) {
            if(handler && entry.fn!==handler && entry.invoke!==handler && entry.fn.listener!==handler)continue;
            entry.stop();
            if(firstOnly)break;
          }
          if(handler==null)delete table[key];
        }
        function noop() {}
        noop.stop=noop.unsubscribe=noop;
        const relayed=new Set(['message_received','message_sent','message_swiped','message_deleted',
          'message_edited','message_updated','character_message_rendered','user_message_rendered',
          'generation_started','generation_ended','chat_id_changed']);
        function announce(key,args) {
          if(replayable(key))cached.set(key,args);
          if(mode!=='resident')return;
          // Private lifecycle events stay local. The inline reader receives
          // a message index or an opaque chat identifier, never prompt data.
          if(relayed.has(key)) {
            const arg=args[0];
            post({type:'inlineEvent',event:relayName(key),args:typeof arg==='number'||typeof arg==='string'?[arg]:[]});
          } else if(key && !trusted.has(key) && !Object.values(types).includes(key)) {
            try {post({type:'inlineEvent',event:key,args});} catch (_) {}
          }
        }
        // Only the four mutable request events need a per-listener snapshot.
        // Share strings (including long prompts and images) instead of
        // serializing the entire request for each listener.
        function requestSnapshot(value) {
          if(!value || typeof value!=='object')return value;
          if(Array.isArray(value))return value.map(requestSnapshot);
          const result=Object.create(null);
          for(const key of Object.keys(value))result[key]=requestSnapshot(value[key]);
          return result;
        }
        async function deliver(name,args) {
          const key=keyOf(name), list=(table[key] || []).slice();
          const audit=mode==='resident' && requestInputs.get(args[0]);
          let failed=0,first;
          for(const fn of list) {
            let before;
            if(audit)try {before=requestSnapshot(args[0]);} catch (_) {}
            try {await fn.apply(source,args);} catch (error) {
              failed++;
              const detail=failure(fn,error);
              first ||= detail;
              if(audit) {
                audit.failed=true;
                let unchanged=false;
                try {unchanged=sameJSON(before,args[0]);} catch (_) {}
                if(!unchanged && !audit.partial) {
                  audit.partial=true;
                  first={...detail,partial:true};
                }
              }
            }
          }
          trace(key,list.length,failed,first);
        }
        // Despite its historical name emitAndWait starts every listener in
        // the same turn. Only the error receipt waits for returned promises.
        function emitAndWait(name,...args) {
          const key=keyOf(name), list=(table[key] || []).slice(), pending=[];
          let failed=0,first;
          for(const fn of list) {
            const rejected=error=>{failed++;first ||= failure(fn,error);};
            try {
              const result=fn.apply(source,args);
              if(result && typeof result.then==='function')pending.push(Promise.resolve(result).catch(rejected));
            } catch (error) {rejected(error);}
          }
          announce(key,args);
          if(pending.length)void Promise.all(pending).then(()=>trace(key,list.length,failed,first));
          else trace(key,list.length,failed,first);
        }
        Object.assign(source,{autoFireAfterEmit:replayNames,autoFireLastArgs:cached,
          on:(name,fn)=>subscribe(name,fn,'on'),once:(name,fn)=>subscribe(name,fn,'once'),
          makeFirst:(name,fn)=>subscribe(name,fn,'first'),makeLast:(name,fn)=>subscribe(name,fn,'last'),
          off:(name,fn)=>remove(name,fn),removeListener:(name,fn)=>{if(typeof fn==='function')remove(name,fn,true);},
          async emit(name,...args) {
            const key=keyOf(name);
            await deliver(key,args);
            announce(key,args);
            if(mode==='manual')return true;
          },emitAndWait});
        // Incoming relay is a page implementation detail. Scoped script
        // facades must not copy an unguarded delivery route.
        if(mode==='resident')Object.defineProperty(source,'deliver',{value:deliver});
      }
      if(events.__yjBusMode) {
        const mode=events.__yjBusMode;
        delete events.__yjBusMode;
        Object.assign(types,{APP_INITIALIZED:'app_initialized',APP_READY:'app_ready',
          CHAT_CHANGED:'chat_id_changed',GENERATION_AFTER_COMMANDS:'GENERATION_AFTER_COMMANDS',
          CHAT_LOADED:'chatLoaded',CHARACTER_DELETED:'characterDeleted',
          CHARACTER_MANAGEMENT_DROPDOWN:'charManagementDropdown',SMOOTH_STREAM_TOKEN_RECEIVED:'stream_token_received'});
        // Standard names also identify non-public events. Accept subscription
        // without inventing a native action for features that are not present.
        for(const token of [
          'MESSAGE_SENT MESSAGE_RECEIVED MESSAGE_SWIPED MESSAGE_UPDATED MESSAGE_EDITED MESSAGE_DELETED',
          'MESSAGE_FILE_EMBEDDED MESSAGE_SWIPE_DELETED MESSAGE_REASONING_EDITED MESSAGE_REASONING_DELETED',
          'MORE_MESSAGES_LOADED IMPERSONATE_READY GENERATION_STARTED GENERATION_STOPPED GENERATION_ENDED',
          'SD_PROMPT_PROCESSING EXTENSION_SETTINGS_LOADED EXTENSIONS_FIRST_LOAD GROUP_UPDATED MOVABLE_PANELS_RESET',
          'SETTINGS_LOADED SETTINGS_UPDATED SETTINGS_LOADED_BEFORE SETTINGS_LOADED_AFTER MAIN_API_CHANGED',
          'CHATCOMPLETION_MODEL_CHANGED CHATCOMPLETION_SOURCE_CHANGED CHAT_COMPLETION_SETTINGS_READY',
          'CHAT_COMPLETION_PROMPT_READY TEXT_COMPLETION_SETTINGS_READY OAI_PRESET_IMPORT_READY OAI_PRESET_EXPORT_READY',
          'OAI_PRESET_CHANGED_BEFORE OAI_PRESET_CHANGED_AFTER PRESET_CHANGED PRESET_RENAMED PRESET_DELETED PRESET_RENAMED_BEFORE',
          'WORLDINFO_SETTINGS_UPDATED WORLDINFO_UPDATED WORLD_INFO_ACTIVATED WORLDINFO_SCAN_DONE WORLDINFO_ENTRIES_LOADED WORLDINFO_FORCE_ACTIVATE',
          'CHARACTER_EDITOR_OPENED CHARACTER_EDITED CHARACTER_PAGE_LOADED CHARACTER_GROUP_OVERLAY_STATE_CHANGE_BEFORE',
          'CHARACTER_GROUP_OVERLAY_STATE_CHANGE_AFTER CHARACTER_FIRST_MESSAGE_SELECTED CHARACTER_DUPLICATED CHARACTER_RENAMED',
          'CHARACTER_RENAMED_IN_PAST_CHAT CHARACTER_MESSAGE_RENDERED FORCE_SET_BACKGROUND OPEN_CHARACTER_LIBRARY',
          'CHAT_CREATED CHAT_DELETED CHAT_RENAMED GROUP_CHAT_DELETED GROUP_CHAT_CREATED GENERATE_AFTER_COMBINE_PROMPTS',
          'GROUP_MEMBER_DRAFTED GROUP_WRAPPER_STARTED GROUP_WRAPPER_FINISHED ONLINE_STATUS_CHANGED STREAM_REASONING_DONE',
          'FILE_ATTACHMENT_DELETED MEDIA_ATTACHMENT_DELETED IMAGE_SWIPED ITEMIZED_PROMPTS_LOADED ITEMIZED_PROMPTS_SAVED ITEMIZED_PROMPTS_DELETED',
          'CONNECTION_PROFILE_LOADED CONNECTION_PROFILE_CREATED CONNECTION_PROFILE_DELETED CONNECTION_PROFILE_UPDATED',
          'TOOL_CALLS_RENDERED TOOL_CALLS_PERFORMED SECRET_WRITTEN SECRET_DELETED SECRET_ROTATED SECRET_EDITED',
          'PERSONA_CHANGED PERSONA_CREATED PERSONA_UPDATED PERSONA_RENAMED PERSONA_DELETED TTS_JOB_STARTED TTS_AUDIO_READY TTS_JOB_COMPLETE'
        ].join(' ').split(' '))types[token] ??= token.toLowerCase();
        installEmitter(events,[types.APP_INITIALIZED,types.APP_READY],mode);
      }
      window.__stScriptModule.EventEmitter=EventEmitter;
      function helperEvents(active,receiver=()=>events,owner) {
        const scoped=typeof active==='function', owned=new Map();
        const enabled=()=>!scoped || active();
        const unsubscribe=(name,fn,firstOnly=false)=>{
          if(nativeEventHost)name=canonicalEventName(name);
          const group=owned.get(name);
          if(group)for(const record of group)if(fn==null || record.fn===fn) {
            record.stop();
            if(firstOnly)return;
          }
          // A page helper can also be given a concrete eventSource callback.
          // Clearing its own group must never clear the whole shared bus.
          if(!scoped && typeof fn==='function') {
            if(firstOnly)events.removeListener?.(name,fn);
            else events.off?.(name,fn);
          }
        };
        function subscribe(name,fn,method) {
          function empty(){}
          empty.stop=empty.unsubscribe=empty;
          if(nativeEventHost)name=canonicalEventName(name);
          if(!enabled() || typeof fn!=='function' || !name)return empty;
          if(!owned.has(name))owned.set(name,new Set());
          const group=owned.get(name);
          // A once subscription and a persistent one may legitimately use
          // the same function. Moving a listener shouldn't add a third one.
          const once=method==='once',moving=method==='makeFirst' || method==='makeLast';
          let existing;
          for(const row of group)if(row.fn===fn && (moving || row.once===once)) {existing=row;break;}
          if(existing && existing.unsubscribe?.active!==false) {
            if(moving) {
              const result=events[method]?.(name,existing.wrapped);
              if(typeof result==='function')existing.unsubscribe=result;
            }
            return existing.stop;
          }
          if(existing)group.delete(existing);
          const record={fn,once};
          function stop() {
            if(!group.delete(record))return;
            if(!group.size && owned.get(name)===group)owned.delete(name);
            if(record.unsubscribe)record.unsubscribe();
            else events.off?.(name,record.wrapped);
          }
          record.stop=stop.stop=stop.unsubscribe=stop;
          record.wrapped=scoped || once?function(...args) {
            if(!enabled() || (once && !group.has(record)))return;
            if(once)stop();
            return fn.apply(receiver(),args);
          }:fn;
          if(record.wrapped!==fn)record.wrapped.listener=fn;
          if(owner)listenerOwners.set(record.wrapped,scriptOwner(owner));
          group.add(record);
          const register=events[method] || events.on;
          const result=register.call(events,name,record.wrapped);
          if(typeof result==='function')record.unsubscribe=result;
          return stop;
        }
        const getButtonEvent=name=>'xb_script_btn_' + String(name || '');
        return {
          eventOn:(name,fn)=>subscribe(name,fn,'on'),eventOnce:(name,fn)=>subscribe(name,fn,'once'),
          eventMakeFirst:(name,fn)=>subscribe(name,fn,'makeFirst'),eventMakeLast:(name,fn)=>subscribe(name,fn,'makeLast'),
          eventOnButton:(name,fn)=>subscribe(getButtonEvent(name),fn,'on'),getButtonEvent,
          eventEmit:(...args)=>enabled()?events.emit(...args):Promise.resolve(),
          eventEmitAndWait:(...args)=>{
            if(!enabled())return;
            if(typeof events.emitAndWait==='function')events.emitAndWait(...args);
            else void Promise.resolve(events.emit(...args)).catch(()=>report('event','host'));
          },
          eventOff:(name,fn)=>unsubscribe(name,fn),
          eventRemoveListener:(name,fn)=>{if(typeof fn==='function')unsubscribe(name,fn,true);},
          eventClearEvent:name=>unsubscribe(name),
          eventClearListener:fn=>{
            if(typeof fn!=='function')return;
            for(const group of owned.values())for(const row of group)if(row.fn===fn)row.stop();
          },
          eventClearAll:()=>{
            for(const group of owned.values())for(const row of group)row.stop();
          }
        };
      }
      const eventAPI=helperEvents();
      function scriptEvents(active,owner) {
        const listeners=helperEvents(active,()=>source,owner);
        const source={...events,on:listeners.eventOn,once:listeners.eventOnce,
          off:listeners.eventOff,removeListener:listeners.eventRemoveListener,
          makeFirst:listeners.eventMakeFirst,makeLast:listeners.eventMakeLast,
          emit:listeners.eventEmit,emitAndWait:listeners.eventEmitAndWait};
        return {listeners,source};
      }
      // Every module under one mount sees the same event source. Keep the
      // rest of the host exports live, and never infer ownership from timing.
      window.__yjModuleFor=(shared,digest)=>{
        const bindings=moduleBindings.get(digest);
        if(!bindings)return shared;
        if(!bindings.modules) {
          const {listeners,source}=scriptEvents(bindings.active,bindings.owner);
          bindings.stops.add(listeners.eventClearAll);
          bindings.context=()=>({...baseContext(),eventSource:source});
          bindings.source=source;
          bindings.modules=new Map();
        }
        if(!bindings.modules.has(shared)) {
          const module=Object.defineProperties({},Object.getOwnPropertyDescriptors(shared));
          if(shared===window.__stScriptModule)module.eventSource=bindings.source;
          if(shared===window.__stContextModule)module.default=bindings.context;
          module.getContext=bindings.context;
          bindings.modules.set(shared,module);
        }
        return bindings.modules.get(shared);
      };
      Object.assign(helper,eventAPI);
      Object.assign(window,eventAPI,{tavern_events:types,iframe_events:types,eventSource:events,event_types:types});
      const refs = tasks.map(task=>({task,scope:task.scope || 'preset'}));
      const settingsPanel=extensionForms(items,aliases,post);
      contextExtras.registerExtensionSettings=settingsPanel.register;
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
                           'automaticModelCallsAllowed','requiresModelBinding','hasModel','modelBinding','autoRuns']) delete row[k];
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
      function executeTask(item,rewritten) {
        // Import rewriting applies to the body. The commands outside it
        // belong to this same task, in both automatic and manual runs.
        const raw=String(item.commands || '');
        const open=/<<taskjs>>/i.exec(raw);
        if(!open)return execute(item,rewritten ?? raw);
        const tail=raw.slice(open.index+open[0].length);
        const block=/^([\s\S]*)<<\/taskjs>>([\s\S]*)$/i.exec(tail);
        if(!block)return execute(item,rewritten ?? tail.trim());
        return execute(item,rewritten ?? block[1].trim(),{
          before:raw.slice(0,open.index).trim(),after:block[2].trim()
        });
      }
      async function runTask(name,scope,manual=true) {
        const ref = find(name,scope);
        if (!ref || ref.task.disabled || (config.automatic===false && !config.manual)) throw new Error('Task unavailable');
        const t = ref.task, key = contextKey(ref.scope,t.id);
        if (activeTasks.has(key)) throw new Error('Task already running');
        if (t.requiresModelBinding && !manual && !t.automaticModelCallsAllowed) {
          report('binding',t.id); throw new Error('Task requires an approved local profile');
        }
        activeTasks.add(key);
        try {
          if (!/<<taskjs>>/i.test(t.commands || '')) {
            return await taskGeneration({type:'runTask',name:t.id,scope:ref.scope},{...t,scope:ref.scope});
          }
          return await executeTask({...t,manual},t.browserSource);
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
            if (verb.startsWith('inc') || verb.startsWith('dec')) pipe=stringify(variableSum(prev,verb.startsWith('inc')?1:-1));
            else if (verb.startsWith('add')) pipe=stringify(variableSum(prev,value));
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
      // The bundled browser libraries are lazy. A local library explicitly
      // enabled by the player wins and retains its original load ordering.
      const bundled=window.__yjTavernLibraries;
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
        return window[key] ?? (alias ? window[alias] : undefined) ?? bundled?.get(key);
      };
      const hasLibrary=key=>own(supplied,key) || bundled?.has(key) || resolveLibrary(key)!=null;
      const libraries=new Proxy(supplied,{
        get:(_,key)=>resolveLibrary(key),
        set:(_,key,value)=>Reflect.set(supplied,key,value),
        has:(_,key)=>hasLibrary(key),
        ownKeys:()=>[...new Set([...Reflect.ownKeys(supplied),
          ...libraryNames.filter(key=>Object.isExtensible(supplied) && hasLibrary(key))])],
        getOwnPropertyDescriptor(_,key){
          return Object.getOwnPropertyDescriptor(supplied,key) ??
            (Object.isExtensible(supplied) && hasLibrary(key)?
              {configurable:true,enumerable:true,get:()=>resolveLibrary(key)}:undefined);
        }
      });
      function initLibraryShims(target=window) {
        for (const key of libraryNames) {
          const name=libraryAliases[key] || key;
          if (name in target) continue;
          if (bundled?.has(key)) {
            bundled.expose(target,name,target===window ? ()=>bundled.get(key) : ()=>resolveLibrary(key));
          } else {
            const value=resolveLibrary(key);
            if (value!=null) target[name]=value;
          }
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
      // A cached document resumes with the same controls and bindings. A
      // real teardown must also retire frames that never got their own event.
      window.addEventListener?.('pagehide',event=>{
        if(event?.persisted)return;
        settingsPanel.stop();
        resetTaskOutputs(null);
        for(const frame of frames.values())frame.close();
        for(const bindings of scriptBindings.values())bindings.close();
        for(const listeners of bindingListeners.values())listeners.clear();
      });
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
          realm.addEventListener?.('pagehide',event=>{if(!event?.persisted)close();});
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
          '__stChatsModule',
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
          '__stFormatterModule',
          '__stLoaderModule',
          '__stActionLoaderModule',
          '__stMutexModule',
          '__stPowerUserModule',
          '__stUtilsModule',
          '__stI18nModule',
          '__stTokenizersModule',
          '__stReasoningModule',
          '__stSSEModule',
          '__stTemplatesModule',
          '__stRegexModule',
          '__stSlashModule',
          '__stMacrosModule']) {
          if (key in window) target[key]=window[key];
        }
        initLibraryShims(target);
        target.eventSource=args.eventSource;
        installScopedImports(args,frame);
        target.__yjWatchHostValue=(key,read)=>{
          if (!frame.active()) return;
          const stop=watchHostValue(key,read);
          if (stop) frame.stops.add(stop);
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
      function installScopedImports(args,frame) {
        // Parent aliases and static and dynamic imports must retain the same
        // service and task identity as the script's own getContext().
        const modules=new Map(), current=args.getContext();
        for(const [key,props] of Object.entries({
          __stScriptModule:{getContext:args.getContext,eventSource:current.eventSource,
            processCommands:current.processCommands,generateRawData:current.generateRawData,
            sendGenerationRequest:current.sendGenerationRequest,sendStreamingRequest:current.sendStreamingRequest,
            generateQuietPrompt:args.generateQuietPrompt,executeSlashCommands:args.executeSlashCommands,
            executeSlashCommandsWithOptions:args.executeSlashCommandsWithOptions},
          __stExtensionsModule:{getContext:args.getContext},
          __stRequestModule:{ChatCompletionService:current.ChatCompletionService,
            TextCompletionService:current.TextCompletionService},
          __stOpenAIModule:{sendOpenAIRequest:completionSender(current.ChatCompletionService)},
          __stContextModule:{getContext:args.getContext,default:args.getContext},
          __stSlashModule:{executeSlashCommands:args.executeSlashCommands,executeSlashCommandsWithOptions:args.executeSlashCommandsWithOptions}
        })) {
          const shared=window[key];
          if(!shared)continue;
          const module=Object.defineProperties({},Object.getOwnPropertyDescriptors(shared));
          Object.assign(module,props);
          args[key]=module;
          if(frame)frame.realm[key]=module;
          modules.set(shared,module);
        }
        args.__yjImportHost=async address=>{
          if(frame && !frame.active())throw abortError();
          const result=await window.__yjImportHost(address);
          if(frame && !frame.active())throw abortError();
          return modules.get(result) || result;
        };
        if(frame)frame.realm.__yjImportHost=args.__yjImportHost;
      }
      async function execute(item,src,commands) {
        if (item.manual) window.__xbManualRunTasks['task:'+item.id] = Date.now();
        {
          const aliases=variableAPI(item);
          const frame=helperFrame(item,src);
          // A display-only helper needs no request controller. All requests
          // opened by one frame share its cancellation lifetime.
          let lifetime;
          const owner=frame?{...item,frameActive:frame.active,get frameSignal() {
            if(!lifetime) {
              lifetime=new AbortController();
              if(frame.active())frame.stops.add(()=>lifetime.abort());
              else lifetime.abort();
            }
            return lifetime.signal;
          }}:item;
          const script=(s,options)=>frame && !frame.active()?Promise.reject(new Error('Inactive script')):slash(s,owner,options);
          const scopedChatService=chatServiceFor(owner);
          const scopedModels=contextModelAPI(scopedChatService,owner,frame?.realm.document);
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
          // Only another run of this task replaces its bindings. A loose
          // extension with the same ID has a separate installation identity.
          const bindings=frame || beginBindings(item.commands || item.helper?contextKey(item.scope,item.id):item);
          const {listeners,source}=scriptEvents(bindings.active,item);
          bindings.stops.add(listeners.eventClearAll);
          const scoped={...helper,...aliases,...listeners,triggerSlash:script,generateRaw,generate:generateRaw,generateQuietPrompt:generateRaw};
          const ownSlash={executeSlashCommands:script,processCommands:message=>processCommands(message,script),
              executeSlashCommandsWithOptions:(s,options)=>frame && !frame.active()?
                Promise.reject(new Error('Inactive script')):slashResult(s,owner,options)};
          const context=()=>({...baseContext(),...aliases,...ownSlash,...scopedModels,
                             ChatCompletionService:scopedChatService,eventSource:source,
                             generateRaw,generateQuietPrompt:generateRaw});
          const args={...aliases,...ownSlash,...listeners,eventSource:source,TavernHelper:scoped,STscript:script,stscript:script,triggerSlash:script,
                      getContext:context,SillyTavern:{...window.SillyTavern,getContext:context},
                      generateRaw,generate:generateRaw,generateQuietPrompt:generateRaw};
          // Script callbacks keep their own helper across awaits. The shared window
          // never stores a mutable "currently running script" or an inferred owner.
          if (!frame) {
            args.__yjWatchHostValue=(name,read)=>{
              if (!bindings.active()) return;
              const stop=watchHostValue(name,read);
              if (stop) bindings.stops.add(stop);
            };
          }
          if (item.commands || item.helper) {
            if (item.commands || window.xiaobaixStreamingGeneration) {
              const localStatus=statusAPI(item);
              Object.defineProperty(args,'xiaobaixStreamingGeneration',{enumerable:true,get:()=>{
                const existing=window.xiaobaixStreamingGeneration;
                return existing && existing!==sharedStatus?existing:localStatus;
              }});
            }
            // Keep callback identity across repeated reads of window.fn. A
            // fresh bound function per access defeats both off and dedup.
            const viewFor = realm => {
              const bindings=new WeakMap();
              return new Proxy(realm,{
                get(target,key) {
                  if (frame && (key==='top' || (target===window && ['window','globalThis','self'].includes(key)))) return args.parent;
                  if (own(args,key)) return args[key];
                  const value=Reflect.get(target,key,target);
                  if(typeof value!=='function' || value.prototype)return value;
                  const property=Object.getOwnPropertyDescriptor(target,key);
                  if(property && !property.configurable && property.writable===false)return value;
                  if(!bindings.has(value))bindings.set(value,value.bind(target));
                  return bindings.get(value);
                },
                set(target,key,value) {return Reflect.set(target,key,value,target);}
              });
            };
            args.window=viewFor(frame?.realm || window);
            args.globalThis=args.window;
            if (frame) args.parent=viewFor(window);
            else if (!window.parent || window.parent===window) args.parent=args.window;
          }
          try {
            if (frame) installFrame(frame,scoped,args);
            else installScopedImports(args,null);
            const gzip=item.helper && /\bDecompressionStream\b/.test(src) && /\bgzip\b/.test(src);
            if (gzip) {
              try {await setupGzip(frame,item);}
              catch (_) {
                if (!frame || frame.active()) report('gzip',item.id);
                bindings.close();
                return;
              }
              if (!frame.active()) return;
            }
            const Build=frame?.build || AsyncFunction;
            // An exported gzip loader is often a small preamble followed by a
            // bare async IIFE. Preserve the Script completion value so startup
            // waits for its decode and indirect eval, without executing it twice.
            const compile=code=>{
              const iife=gzip && /\(\s*async\s+function(?:\s+[\w$]+)?\s*\(/.test(code) && /\}\s*\)\s*\(\s*\)\s*;?\s*$/.test(code);
              const body=iife?'return await eval('+JSON.stringify(code)+');':'return await (async function(){\n'+code+'\n}).call(window);';
              return new Build(...Object.keys(args),body);
            };
            // A literal pair of tags inside valid JS is still just text.
            // Compile all blocks before running the first command.
            let steps;
            try {steps=[compile(src)];}
            catch (error) {
              if(!commands || error.name!=='SyntaxError')throw error;
              const blocks=src.split(/<<\/taskjs>>([\s\S]*?)<<taskjs>>/i);
              if(blocks.length===1)throw error;
              steps=blocks.map((part,i)=>i%2?part.trim():compile(part.trim()));
            }
            if(commands?.before)steps.unshift(commands.before);
            if(commands?.after)steps.push(commands.after);
            let result;
            for(const step of steps) {
              if(!bindings.active())throw abortError();
              if(typeof step==='function')result=await step(...Object.values(args));
              else if(step)result=await script(step);
            }
            return result;
          } catch (error) {bindings.close();throw error;}
        }
      }

      const ambiguousTools=new Set(), presetTools=new WeakSet();
      function registerFunctionTool(def,description,parameters,action) {
        if(typeof def==='string')def={name:def,description,parameters,action};
        if (!def || !def.name || typeof def.action !== 'function') throw new Error('Missing tool handler');
        const name=String(def.name), prior=tools.get(name);
        if(prior && prior.action!==def.action) {ambiguousTools.add(name);return;}
        tools.set(name,def);
      }
      function unregisterFunctionTool(name) {
        ambiguousTools.delete(String(name));return tools.delete(String(name));
      }
      const toolAPI={registerFunctionTool,unregisterFunctionTool,
                     isToolCallingSupported:settings=>config.toolMode!==false && settings?.function_calling!==false,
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
            if (first>last) [first,last]=[last,first];
          }
        }
        const results=[];
        for (let i=Math.max(0,first);i<=Math.min(last,n-1);i++) {
          const m=chat[i];
          if (!m) continue;
          const role=m.extra?.type==='narrator'?'system':m.role || (m.is_system?'system':m.is_user?'user':'assistant');
          const hidden=!!(m.is_hidden ?? m.is_system);
          if (opts?.role && opts.role!=='all' && opts.role!==role) continue;
          if (opts?.hide_state && opts.hide_state!=='all' && (opts.hide_state==='hidden')!==hidden) continue;
          const item=bindMessage({...m,role,message_id:i,message:m.mes ?? m.message ?? '',is_hidden:hidden});
          // Keep the active index without exposing any other candidate.
          item.swipes=[];
          item.swipes[item.swipe_id]=item.message;
          item.swipes_data=item.variables;
          if (opts?.include_swipes) {
            item.swipes_info=[];
            item.swipes_info[item.swipe_id]=item.extra;
          }
          results.push(item);
        }
        return results;
      };
      helper.getChatMessages=window.getChatMessages=getChatMessages;
      if (typeof original.setChatMessages==='function') helper.setChatMessages=window.setChatMessages=items=>{
        const textEdits=[],otherEdits=[];
        const chat=getContext().chat || [];
        for (const item of Array.isArray(items)?items:[]) {
          if (item?.message_id==null) continue;
          const index=messageIndex(item,chat.length);
          if (index==null || index<0 || index>=chat.length) continue;
          const row=chat[index];
          if (readOnlyMessage(row) || readOnlyMessage(item)) {report('hearing','message');continue;}
          if (readOnlyHistory && !pendingUser(row)) rejectRewindEdit();
          if (!messageKey(row) || (item.turn_id && item.turn_id!==row.turn_id) ||
              (item.swipe_id!=null && item.swipe_id!==row.swipe_id) ||
              (typeof item.is_user==='boolean' && item.is_user!==!!row.is_user)) continue;
          const values=item.data ?? item.variables?.[row.swipe_id];
          const value=item.message ?? item.mes;
          const pending=typeof value==='string' && pendingUser(row);
          if (pending) {
            // Preflight before earlier writes. The direct setter still owns
            // the live check because a pending row can be replaced or sealed.
            if (otherEdits.length && value!==row.mes) requirePendingText(row,value);
          } else if (typeof value==='string' && value!==(row.mes ?? row.message)) {
            if (!hasMessageText(value)) {
              report('messageText','message');
              throw new Error('An existing message cannot be empty');
            }
            textEdits.push({message_id:index,message:value});
          }
          const data=dictionary(values)?values:null;
          if (pending || data) otherEdits.push({row,pending,value,data});
        }
        for (const {row,pending,value,data} of otherEdits) {
          if (pending) row.mes=value;
          if (data) writeMessage(row,data);
        }
        const result=original.setChatMessages(textEdits);
        for(const edit of textEdits) {
          const row=getContext().chat[edit.message_id];
          if(row?.mes===edit.message)noteDeliveredText(row,edit.message,edit.message_id);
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
      let characterRevision=0, characterPageRetired=false, confirmedUserName, receiveCharacterEpoch;
      function rosterMember(index) {
        const entry=roster[index];
        if (entry && characters[index]===entry.row && entry.row.avatar===entry.avatar &&
            entry.row.name===entry.name) return entry;
      }
      const selectedCharacter=()=>rosterMember(selectedID)?.row;
      function hasBoundCharacterSelection() {
        return !characterPageRetired && selectedID===chid && (!roster.length || !!rosterMember(chid));
      }
      function currentCharacterName() {
        return selectedName ?? getContext().name2 ?? roster[chid]?.name ?? '';
      }
      function resetCharacterSelection() {
        characterRevision++;
        selectedID=chid;
        selectedName=undefined;
        refreshHostBindings('this_chid','name2','shouldWIAddPrompt');
      }
      function setCharacterId(value) {
        characterRevision++;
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
        refreshHostBindings('this_chid','name2','shouldWIAddPrompt');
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
          const selection=characterRevision;
          const before=pendingFields.get(key) || Promise.resolve();
          const operation=before.then(async()=>{
            if(selection!==characterRevision || !hasBoundCharacterSelection())
              throw new Error('The character changed before the field was submitted');
            const reply=await call({type:'writeCardField',avatar:fixedAvatar,fingerprint:signature,
              field:key,revision:own(revisions,key)?revisions[key]:'',deleted,...(deleted?{}:{value:next})});
            if(!reply?.revision || selection!==characterRevision || !hasBoundCharacterSelection())
              throw new Error('The character field was not confirmed for this page');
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
      function setWorldInfoButtonClass(id,forceValue) {
        if (id===undefined && forceValue===undefined) return;
        const world=characters[id]?.data?.extensions?.world;
        const active=forceValue===undefined?!!world && catalog.names.includes(world):!!forceValue;
        for(const key of ['set_character_world','world_button'])
          document.getElementById?.(key)?.classList?.toggle('world_set',active);
      }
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
        setWorldInfoButtonClass(chid);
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
              (request?.file_name!==config.session && (!config.chatAlias || request?.file_name!==config.chatAlias))) return null;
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
      const deletingBooks=new Set();
      async function deleteWorldInfo(name) {
        if (typeof name!=='string' || !name || !catalog.names.includes(name) || !config.session ||
            !hasBoundCharacterSelection() || config.manual || readOnlyHistory || deletingBooks.has(name) ||
            saving.has(name) || [catalog.global,catalog.character,catalog.persona].some(group=>group.includes(name)))
          return false;
        deletingBooks.add(name);
        try {
          // Only the active native panel can review an entire book. The
          // receipt names the committed target. No JS flags bypass that review.
          const result=await call({type:'deleteWorldInfo',session:config.session,name});
          if (result?.deleted!==name) return false;
          worldInfoCache.delete(name);
          awaitingBinding.delete(name);
          if (bindingReceipt?.name===name) bindingReceipt=null;
          if (boundChatBook===name) boundChatBook='';
          if (metadata[METADATA_KEY]===name) metadata[METADATA_KEY]='';
          try {
            const latest=await readCatalog();
            if (!Array.isArray(latest?.names)) throw new Error('World book list unavailable');
            applyCatalog(latest);
          } catch (_) {
            // A refresh failure cannot undo the native commit.
            for (const list of [catalog.names,catalog.chat]) {
              const at=list.indexOf(name);
              if (at>=0) list.splice(at,1);
            }
            report('worldbookRefresh','host');
          }
          try {await events.emit(types.WORLDINFO_SETTINGS_UPDATED);}
          catch (_) {report('worldbookRefresh','host');}
          return true;
        } catch (_) {return false;}
        finally {deletingBooks.delete(name);}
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
        if (deletingBooks.has(name)) throw new Error('World book deletion under review');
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
        const selection=characterRevision;
        const result=await readCatalog();
        if (selection!==characterRevision || !hasBoundCharacterSelection() ||
            !Array.isArray(result?.character) || !name || !result.names?.includes(name))
          throw new Error('World book unavailable');
        const previous=result.character[0] || '';
        if (previous===name) { applyCatalog(result); return; }
        if (!canRequestPrimary() || result.speakerBookAvatar!==speakerBookAvatar ||
            result.global?.includes(name) || result.persona?.includes(name) || result.confirmedChatBinding===name)
          throw new Error('Read-only character binding. Change the character book in the workshop');
        if ((catalog.character[0] || '')!==previous) throw new Error('Character binding changed. Refresh the world book list');
        const saved=await call({type:'bindCharacterWorldbook',name,previous,avatar:speakerBookAvatar,session:config.session});
        if (selection!==characterRevision || !canRequestPrimary() || saved?.name!==name)
          throw new Error('Speaker book binding was not confirmed');
        const latest=await readCatalog();
        if (selection!==characterRevision || !canRequestPrimary() || latest?.speakerBookAvatar!==speakerBookAvatar ||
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
      const authorNoteKey='2_floating_prompt';
      if (!dictionary(settings.note)) settings.note={allowWIScan:false};
      function shouldIncludeAuthorNote() {
        if (!config.session || (selectedID===undefined && !groupId)) return false;
        const interval=Number(metadata.note_interval ?? settings.note?.defaultInterval ?? 1);
        if (interval===1) return true;
        if (!Number.isInteger(interval) || interval<=0) return false;
        const chat=getContext().chat;
        if (!Array.isArray(chat)) return false;
        const count=chat.reduce((total,message)=>total+(message?.is_user?1:0),0);
        return count>0 && count%interval===0;
      }
      // World-book contributions are scoped to this scan. Keep the underlying
      // note for the next scan and never save the expanded version as metadata.
      let composedNote;
      function authorNoteText(note) {
        const value=metadata.note_prompt ?? note.default ?? '';
        const entry=selectedID!==undefined && Array.isArray(note.chara) &&
          note.chara.find(row=>row?.name===getCharaFilename());
        if(!entry?.useChara || typeof entry.prompt!=='string')return value;
        if(entry.position===1)return entry.prompt+'\n'+value;
        if(entry.position===2)return value+'\n'+entry.prompt;
        return entry.prompt;
      }
      function composeWorldNote(target,world,refresh=false) {
        const current=target[authorNoteKey];
        const source=refresh?undefined:composedNote && current===composedNote.result ? composedNote.source : current;
        const note=settings.note || {};
        const text=source?.value ?? authorNoteText(note);
        const chunks=[...(world.anBefore || []),text,...(world.anAfter || [])];
        const value=shouldIncludeAuthorNote()?chunks.filter(part=>part!=='').join('\n'):'';
        const result=value ? {...source,value,position:source?.position ?? metadata.note_position ?? note.defaultPosition ?? 1,
          depth:source?.depth ?? metadata.note_depth ?? note.defaultDepth ?? 4,
          role:source?.role ?? metadata.note_role ?? note.defaultRole ?? 0,
          scan:source?.scan ?? note.allowWIScan ?? false} : undefined;
        if (result) target[authorNoteKey]=result;
        else delete target[authorNoteKey];
        if (target===localPrompts) composedNote={source,result};
      }
      async function getWorldInfoPrompt(chat,maxContext,isDryRun=false,globalScanData) {
        const scan=await checkWorldInfo(chat,maxContext,isDryRun,globalScanData);
        const output={worldInfoString:scan.worldInfoBefore+scan.worldInfoAfter,
          worldInfoBefore:scan.worldInfoBefore,worldInfoAfter:scan.worldInfoAfter,
          worldInfoExamples:scan.EMEntries,worldInfoDepth:scan.WIDepthEntries,
          anBefore:scan.ANBeforeEntries,anAfter:scan.ANAfterEntries,outletEntries:scan.outletEntries};
        if (!isDryRun) {
          composeWorldNote(localPrompts,output);
          if (scan.allActivatedEntries.size && types.WORLD_INFO_ACTIVATED)
            await events.emit(types.WORLD_INFO_ACTIVATED,Array.from(scan.allActivatedEntries));
        }
        return output;
      }
      async function checkWorldInfo(chat,maxContext,isDryRun,globalScanData={}) {
        refreshHostBindings('shouldWIAddPrompt');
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
      function duplicateWorldInfoEntry(data,uid) {
        if (!dictionary(data?.entries) || !own(data.entries,uid) || !dictionary(data.entries[uid])) return;
        const fields=copy(data.entries[uid]);
        // A duplicated entry must never claim the original native identity or
        // carry the reviewed deletion / read-only state of the source row.
        for (const key of ['id','uid','readonly','world','_yjNew','_yjRevision']) delete fields[key];
        const row=createWorldInfoEntry(data.name,data);
        if (!row) return;
        Object.assign(row,fields);
        return row;
      }
      function getFreeWorldName(name,{stripIndex=true}={}) {
        const base=String(name ?? 'New World');
        const stem=stripIndex ? base.replace(/\s*\(\d+\)$/,'') : base;
        const occupied=new Set(catalog.names);
        let index=1;
        while (occupied.has(stem+' ('+index+')')) index++;
        return stem+' ('+index+')';
      }
      function splitKeywordsAndRegexes(input) {
        const result=[];
        let part='', inExpression=false, escaped=false;
        for (const ch of String(input ?? '')) {
          if (ch===',' && !inExpression) {
            const value=part.trim();
            if (value.startsWith('/') && !window.__stWorldInfoModule.parseRegexFromString(value)) {
              result.push(...value.split(',').map(v=>v.trim()).filter(Boolean));
            } else if (value) result.push(value);
            part=''; escaped=false;
            continue;
          }
          if (ch==='/' && !escaped && (inExpression || !part.trim())) inExpression=!inExpression;
          escaped=ch==='\\' && !escaped;
          part+=ch;
        }
        if (part.trim()) result.push(part.trim());
        return result;
      }
      function sortWorldInfoEntries(rows,{customSort}={}) {
        const selected=document.getElementById?.('world_info_sort_order')?.selectedOptions?.[0]?.dataset;
        const field=customSort?.sortField ?? selected?.field ?? 'order';
        const rule=customSort?.sortRule ?? selected?.rule;
        const sign=(customSort?.sortOrder ?? selected?.order)==='asc'?1:-1;
        const priority=row=>row.disable?2:row.constant?0:1;
        function compare(lhs,rhs) {
          if (rule==='custom') return lhs.displayIndex-rhs.displayIndex;
          if (rule==='priority') return priority(lhs)-priority(rhs);
          const a=lhs[field], b=rhs[field];
          if (typeof a==='string' && typeof b==='string')
            return sign*(rule==='length'?a.length-b.length:a.localeCompare(b));
          return sign*(Number(a)-Number(b));
        }
        return rows.sort((a,b)=>compare(a,b) || b.order-a.order || a.uid-b.uid);
      }
      async function getSortedEntries() {
        const selected=characterRevision;
        const snapshot=JSON.stringify(catalog);
        const used=new Set();
        const parts={};
        for (const [field,source] of [['globalLore','global'],['chatLore','chat'],
            ['personaLore','persona'],['characterLore','character']]) {
          const rows=parts[field]=[];
          for (const name of [...catalog[source]]) {
            if (used.has(name)) continue;
            used.add(name);
            const book=await loadWorldInfo(name);
            if (!book || selected!==characterRevision || snapshot!==JSON.stringify(catalog))
              throw new Error('World book selection changed during loading');
            for (const row of Object.values(book.entries)) rows.push({...row,world:name});
          }
        }
        await events.emit(types.WORLDINFO_ENTRIES_LOADED,parts);
        if (selected!==characterRevision || snapshot!==JSON.stringify(catalog))
          throw new Error('World book selection changed during processing');
        const result=[];
        for (const scope of ['chatLore','personaLore','characterLore','globalLore']) {
          for (const row of parts[scope].sort((a,b)=>b.order-a.order)) {
            const decorators=[];
            let content=String(row.content ?? '');
            if (content.startsWith('@@')) {
              const lines=content.split('\n');
              let fallback=false;
              for (const [i,line] of lines.entries()) {
                if (!line.startsWith('@@')) { content=lines.slice(i).join('\n');break; }
                if (line.startsWith('@@@') && !fallback) continue;
                const candidate=line.replace(/^@@@/,'@@');
                fallback=!/^@@(?:activate|dont_activate)/.test(candidate);
                if (!fallback) decorators.push(candidate);
              }
            }
            const entry={...row,decorators,content};
            result.push({...entry,hash:window.__stUtilsModule.getStringHash(JSON.stringify(entry))});
          }
        }
        return copy(result);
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
        if (uid==null) return;
        const row=data.originalData.entries.find(item=>String(item?.uid ?? item?.id)===String(uid));
        if (!dictionary(row)) return;
        const [key,child]=path.split('.');
        if (child) {
          if (!dictionary(row[key])) row[key]={};
          row[key][child]=copy(value);
        } else row[key]=copy(value);
      }
      function deleteWIOriginalDataValue(data,uid) {
        const entries=data?.originalData?.entries;
        if (uid==null || !Array.isArray(entries)) return;
        const index=entries.findIndex(item=>String(item?.uid ?? item?.id)===String(uid));
        if (index>=0) entries.splice(index,1);
      }
      const worldDefaults={world_info_depth:4,world_info_min_activations:0,world_info_min_activations_depth_max:0,
        world_info_budget:25,world_info_budget_cap:0,world_info_recursive:true,world_info_case_sensitive:false,
        world_info_match_whole_words:false,world_info_include_names:true,world_info_overflow_alert:false,
        world_info_use_group_scoring:false,world_info_character_strategy:1,world_info_max_recursion_steps:0};
      const getWorldInfoSettings=()=>({world_info:worldInfo,...worldDefaults,
        yjReadOnlyBindings:!canRequestPrimary(),yjReadOnlyScan:true,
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
        createNewWorldInfo,deleteWorldInfo,deleteWorldInfoEntry,convertCharacterBook,checkWorldInfo,getWorldInfoPrompt,
        setWorldInfoButtonClass,deleteWorldbook:deleteWorldInfo,deleteLorebook:deleteWorldInfo,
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
      function readPresetExtensionField({name,path}={}) {
        if(name && name!==getLoadedPresetName())return null;
        let value=original.getPreset?.()?.extensions ?? {};
        for(const key of path?(Array.isArray(path)?path:String(path).split('.')):[]) {
          if(!value || typeof value!=='object' || !own(value,key))return null;
          value=value[key];
        }
        return copy(value);
      }
      const getPresetManager=()=>({...manager(),apiId:'openai',getCurrentPresetName:getLoadedPresetName,
        readPresetExtensionField,savePreset});
      const getPresetNames=()=>original.getPresetNames?.() || [getLoadedPresetName()];
      function checkPresetName(name) {
        if (name && name!=='current' && name!=='in_use' && name!==getLoadedPresetName()) throw new Error('Only the active preset is available');
      }
      const getPreset=name=>{
        checkPresetName(name);
        return copy(original.getPreset?.(name) || {});
      };
      let presetWrite,presetBase,queuedPresetSync,pairedOrder,updatePresetIndex,presetEpoch=0;
      const enabledById=order=>new Map(order.map(row=>[row.identifier,row.enabled]));
      function rememberPreset(live) {
        const extensions=Object.create(null);
        for(const [key,fields] of Object.entries(live?.extensions || {})) {
          if(key!=='regex_scripts' && dictionary(fields))extensions[key]=copy(fields);
        }
        presetBase={extensions,enabled:enabledById(live?.prompt_order?.[0]?.order || [])};
        pairedOrder=null;
      }
      function extensionEdits(src) {
        const changes=Object.create(null);
        for(const [name,old] of Object.entries(presetBase?.extensions || {})) {
          const fields=src?.[name];
          if(!dictionary(fields))continue;
          const edited=Object.entries(fields).filter(([key,value])=>!sameJSON(old[key],value));
          if(edited.length)changes[name]=Object.fromEntries(edited);
        }
        return Object.keys(changes).length?{extensionChanges:copy(changes)}:{};
      }
      // TavernHelper edits prompts[].enabled. ST's order editor edits the
      // matching order row. Reconcile whichever changed from the shared base.
      function reconcileSwitches(prompts,order) {
        const byId=new Map(prompts.map(row=>[row?.identifier,row]));
        for(const item of order) {
          const row=byId.get(item?.identifier);
          if(!row || !item)continue;
          const previous=presetBase?.enabled.get(item.identifier);
          if(typeof row.enabled==='boolean' && (item.enabled===undefined || item.enabled===previous))
            item.enabled=row.enabled;
          else if(typeof item.enabled==='boolean')row.enabled=item.enabled;
        }
      }
      function acceptedRows(current,before,written) {
        if(sameJSON(current,before))return written;
        if(![current,before,written].every(Array.isArray))return current;
        // A label edit must not resurrect old bodies. Preserve later edits
        // by identifier even when either editor moved the rows.
        const byId=rows=>new Map(rows.map(row=>[row?.identifier,row]));
        const base=byId(before),draft=byId(current),saved=byId(written);
        const moved=current.length!==before.length || current.some((row,i)=>row?.identifier!==before[i]?.identifier);
        return (moved?current:written).map(row=>{
          const id=row?.identifier,old=base.get(id),live=draft.get(id),next=saved.get(id);
          if(!old || !live || !next)return row;
          const updates=Object.entries(next).filter(([key])=>sameJSON(live[key],old[key]));
          return {...live,...Object.fromEntries(updates)};
        });
      }
      window.__yjSyncActivePreset=(oai,send)=>{
        if(presetWrite) {
          // Coalesce repeated requests without losing the receipt awaited by dismissal.
          queuedPresetSync=Object.assign(queuedPresetSync || {},{oai,send});
          return;
        }
        const prompts=Array.isArray(oai.prompts)?oai.prompts:[];
        const rows=oai.prompt_order?.[0]?.order,order=Array.isArray(rows)?rows:[];
        reconcileSwitches(prompts,order);
        // Settings can be edited in place, without calling replacePreset.
        // Keep an unacknowledged controller draft dirty on save failure.
        if(extensionEdits(oai.extensions).extensionChanges) {
          savePreset('current',oai);
          return;
        }
        send({type:'syncPresetEntries',order,prompts});
        if(presetBase)for(const item of order)if(item)presetBase.enabled.set(item.identifier,item.enabled);
      };
      const replacePreset=(name,data)=>{
        if (readOnlyHistory) rejectRewindEdit();
        checkPresetName(name);
        if (!data || typeof data!=='object' || Array.isArray(data)) throw new Error('Invalid preset');
        // Prompt controllers need a native receipt before switching their UI.
        // Keep the synchronous prompt-only interface used by older helpers.
        if(dictionary(data.extensions) && Object.keys(presetBase?.extensions || {}).length)
          return savePreset(name,data);
        const draft={};
        for (const key of ['prompts','prompt_order']) if(Array.isArray(data[key])) draft[key]=copy(data[key]);
        if (!Object.keys(draft).length || !original.setPreset) throw new Error('Only prompt edits are supported');
        return original.setPreset(name,draft);
      };
      function savePreset(name='current',data) {
        const write=writePreset(name,data,presetWrite);
        const finish=()=>{
          if(presetWrite!==done)return;
          presetWrite=null;
          if(queuedPresetSync) {
            const sync=queuedPresetSync;
            queuedPresetSync=null;
            window.__yjSyncActivePreset(sync.oai,sync.send);
            // The flush can start a controller save of its own.
            sync.receipt=presetWrite;
          }
        };
        const done=write.then(finish,finish);
        presetWrite=done;
        return write;
      }
      async function writePreset(name,data,previous) {
        if (readOnlyHistory) rejectRewindEdit();
        if (dictionary(name) && data===undefined) {data=name;name='current';}
        if(previous) {
          // Freeze this tap now. Compute deltas only after the prior save
          // settles, and never replay them against a newly loaded preset.
          checkPresetName(name);
          const epoch=presetEpoch;
          data=data===undefined?getPreset(name):copy(data);
          const order=data?.prompt_order?.[0]?.order;
          if(Array.isArray(data?.prompts) && Array.isArray(order))reconcileSwitches(data.prompts,order);
          await previous;
          if(presetEpoch!==epoch)throw new Error('Preset changed');
        }
        const before=getPreset(name);
        const src=data===undefined?before:data;
        const changes=extensionEdits(src?.extensions ?? before.extensions);
        if (!dictionary(src) || (!Array.isArray(src.prompts) && !Array.isArray(src.prompt_order) && !changes.extensionChanges))
          throw new Error('Only prompt edits are supported');
        const prompts=copy(src.prompts ?? before.prompts ?? []);
        const groups=copy(src.prompt_order ?? before.prompt_order ?? []);
        // Some helpers save the same clone first as in_use, then by name.
        // The second stale order must not undo the prompt switches just saved.
        if(name===getLoadedPresetName() && pairedOrder && sameJSON(groups,pairedOrder) &&
           sameJSON(prompts,before.prompts) && !changes.extensionChanges && groups[0])
          groups[0].order=copy(before.prompt_order[0].order);
        const activeGroup = Array.isArray(groups)
          ? (groups.find(g => g && g.character_id === 100001) || groups.find(g => g && Array.isArray(g.order) && g.order.length) || groups[0])
          : null;
        const order=activeGroup?.order ?? [];
        const valid=rows=>Array.isArray(rows) && rows.every(row=>typeof row?.identifier==='string' && row.identifier.trim());
        if (!Array.isArray(groups) || !valid(order) || !valid(prompts) || !(prompts.length || order.length))
          throw new Error('Invalid prompt group');
        const rawOrder=name==='in_use'?copy(groups):null;
        reconcileSwitches(prompts,order);
        const base=presetBase;
        const result=await call({type:'savePreset',name:name||'current',prompts,order,...changes});
        if (result?.saved!==true && result?.pending!==true) throw new Error('Preset changed');
        const live=original.getPreset?.(name);
        if (live && presetBase===base) {
          live.prompts=acceptedRows(live.prompts,before.prompts,prompts);
          if(sameJSON(live.prompt_order,before.prompt_order))live.prompt_order=groups;
          else if(live.prompt_order?.[0] && live.prompt_order[0].character_id===before.prompt_order?.[0]?.character_id)
            live.prompt_order[0].order=acceptedRows(live.prompt_order[0].order,before.prompt_order?.[0]?.order,order);
          // Only the acknowledged fields are clean. Later context edits
          // still belong to the queued settings flush.
          for(const [key,fields] of Object.entries(changes.extensionChanges || {})) {
            const current=live.extensions?.[key];
            for(const [field,value] of Object.entries(fields)) {
              if(current && sameJSON(current[field],before.extensions?.[key]?.[field]))current[field]=copy(value);
              base.extensions[key][field]=value;
            }
          }
          if(base)base.enabled=enabledById(order);
          updatePresetIndex?.();
          pairedOrder=rawOrder;
        }
        return result;
      }
      const updatePresetWith=async(name,fn)=>{
        const draft=getPreset(name);
        const updated=await fn(draft);
        return replacePreset(name,updated ?? draft);
      };
      // OpenAI-compatible is a transport format, not a guarantee that the model
      // uses one of these vocabularies. Keep estimates separate from token IDs.
      const tokenizers=Object.freeze({NONE:0,GPT2:1,OPENAI:2,LLAMA:3,NERD:4,NERD2:5,API_CURRENT:6,
        MISTRAL:7,YI:8,API_TEXTGENERATIONWEBUI:9,API_KOBOLD:10,CLAUDE:11,LLAMA3:12,GEMMA:13,JAMBA:14,
        QWEN2:15,COMMAND_R:16,NEMO:17,DEEPSEEK:18,COMMAND_A:19,BEST_MATCH:99});
      function getTokenizerModel() {
        return String(getChatCompletionModel() || '');
      }
      function encodingName(type,model) {
        if (type===tokenizers.GPT2) return 'r50k_base';
        if (![tokenizers.OPENAI,tokenizers.API_CURRENT,tokenizers.BEST_MATCH].includes(type)) return;
        const id=String(model ?? getTokenizerModel()).toLowerCase().replace(/^openai\//,'');
        if (/^(?:o200k_base|gpt-4o|chatgpt-4o|gpt-4\.[15]|gpt-5(?:\.\d+)?|o[134])(?:-|$)/.test(id)) return 'o200k_base';
        if (/^(?:cl100k_base|gpt-3\.5|gpt-35|gpt-4|text-embedding-(?:ada-002|3))(?:-|$)/.test(id)) return 'cl100k_base';
        if (/^(?:gpt2|r50k_base|davinci|ada|babbage|curie)$/.test(id)) return 'r50k_base';
      }
      const vocabulary=(type,model)=>window.__yjTokenizers?.[encodingName(type,model)];
      function getTextTokens(type, text, model) {
        const codec=vocabulary(type,model);
        if (!codec || typeof text!=='string') return [];
        const ids=codec.encode(text,{disallowedSpecial:new Set()});
        Object.defineProperty(ids,'chunks',{get:()=>ids.map(i=>codec.decode([i]))});
        return ids;
      }
      function decodeTextTokens(type, ids, model) {
        const codec=vocabulary(type,model);
        if (!codec || !Array.isArray(ids)) return {text:'',chunks:[]};
        return {text:codec.decode(ids),chunks:ids.map(i=>codec.decode([i]))};
      }
      function getTokenCount(text,padding=0) {
        const codec=typeof text==='string' && vocabulary(tokenizers.BEST_MATCH);
        const n=codec?codec.encode(text,{disallowedSpecial:new Set()}).length:estimateCount(text);
        return n+(Number(padding)||0);
      }
      function estimateCount(input) {
        const text=typeof input==='string'?input:JSON.stringify(input ?? '');
        let total=0, ascii=0;
        for (const ch of text) {
          if (ch.codePointAt(0)<=127) ascii++;
          else {total+=Math.ceil(ascii/4)+1;ascii=0;}
        }
        return total+Math.ceil(ascii/4);
      }
      const getTokenCountAsync=async (text,padding=0)=>getTokenCount(text,padding);
      const chatSources=Object.freeze(Object.fromEntries(['openai','custom','claude','makersuite','vertexai',
        'cohere','deepseek','xai','groq','openrouter','mistralai','ai21','perplexity','electronhub','chutes',
        'nanogpt','aimlapi','pollinations','moonshot','fireworks','cometapi','azure_openai','zai','siliconflow',
        'workers_ai','minimax'].map(source=>[source.toUpperCase(),source])));
      function getChatCompletionModel(settings) {
        const state=settings || getContext().chatCompletionSettings || window.__stOpenAIModule?.oai_settings || {};
        const source=state.chat_completion_source || 'openai';
        const key=source==='makersuite'?'google_model':source+'_model';
        return state.model || state[key] || state.openai_model || state.custom_model || config.model || '';
      }
      const sourceIDs={user_input:1,ai_output:2,slash_command:3,world_info:5,reasoning:6};
      const regexPlacement={USER_INPUT:1,AI_OUTPUT:2,SLASH_COMMAND:3,WORLD_INFO:5,REASONING:6};
      let nativeRegexes=config.catalog?.nativeRegexes || [],revision=config.catalog?.regexRevision;
      let globalRevision=config.catalog?.globalRegexRevision;
      let characterRegexes=copy(config.catalog?.cardRegexes || []);
      const boundRegexName=getLoadedPresetName();
      let presetCatalog=config.catalog;
      function isPresetScriptsAllowed(apiId,name) {
        return apiId==='openai' && !!name && name===boundRegexName && name===getLoadedPresetName() &&
          !!config.preset && config.preset===presetCatalog?.presetRegexOwner;
      }
      const hasPresetRegex=()=>isPresetScriptsAllowed('openai',boundRegexName);
      // Only the name of the bound, explicitly authorized version is visible
      // to ST. This derived view is neither a preference nor a write capability.
      Object.defineProperty(settings,'preset_allowed_regex',{
        get:()=>({openai:hasPresetRegex()?[boundRegexName]:[]}),set(){},enumerable:false,configurable:true
      });
      const regexRows=()=>[...nativeRegexes,...(hasPresetRegex()?presetCatalog.presetRegexes || []:[]),
        ...(hasBoundCharacterSelection()?characterRegexes:[])];
      function regexPlacements(row) {
        if (row.empty_placement) return [];
        if (row.stages.includes('source') && (row.scope==='character' || row.scope==='preset') &&
            (!row.placement?.length || (row.scope==='character' && row.tavern===false))) return [];
        return row.placement?.length ? row.placement : [1,2];
      }
      function presentRegex(row) {
        const where=regexPlacements(row);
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
        const targetScope=scopeName(opts);
        if (targetScope==='global') {
          if (!config.session || !globalRevision || !Array.isArray(rows) ||
              rows.some(row=>!row || typeof row!=='object' || (row.scope && scopeName(row)!=='global' && scopeName(row)!=='all'))) {
            throw new Error('Only an explicit global regex list can be replaced');
          }
          const reply=await call({type:'replaceTavernRegexes',session:config.session,scope:'global',revision:globalRevision,rows:copy(rows)});
          if (!reply?.revision || !Array.isArray(reply.rows)) throw new Error('Regex changes were not saved');
          nativeRegexes=reply.rows;
          globalRevision=reply.revision;
          if (types.SETTINGS_UPDATED) await events.emit(types.SETTINGS_UPDATED);
          return getTavernRegexes({scope:'global'});
        }
        if (targetScope!=='session' || !config.session || !revision || !Array.isArray(rows) ||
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
          if (!regexPlacements(row).includes(where)) continue;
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
      async function localRequest(path,input,init,model) {
        const json=(data,status=200)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json'}});
        if (String(init?.method || input?.method || 'GET').toUpperCase()!=='POST') return json({error:'method'},405);
        if (path.endsWith('/status')) return json({error:'offline',configured:!!getChatCompletionModel()},503);
        try {
          let body=init?.body;
          if (body==null && input?.clone) body=await input.clone().text();
          const data=typeof body==='string'?JSON.parse(body):body;
          if (path.startsWith('/api/tokenizers/')) {
            const type=path.includes('/gpt2/')?tokenizers.GPT2:tokenizers.OPENAI;
            const text=typeof data==='string'?data:data?.text;
            const codec=vocabulary(type,model);
            if (path.endsWith('/count')) {
              if (!codec || typeof text!=='string') return json({token_count:estimateCount(data),estimated:true});
              return json({token_count:getTextTokens(type,text,model).length,estimated:false,encoding:encodingName(type,model)});
            }
            if (!codec) return json({error:'tokenizer_unavailable'},422);
            if (path.endsWith('/decode') && Array.isArray(data?.ids))
              return json(decodeTextTokens(type,data.ids,model));
            if (path.endsWith('/encode') && typeof text==='string') {
              const ids=getTextTokens(type,text,model);
              return json({ids,chunks:ids.chunks,count:ids.length});
            }
            return json({error:'invalid_tokenizer_input'},400);
          }
          if(path==='/api/settings/save'){
            if(readOnlyHistory)return json({error:'read_only'},403);
            if(!dictionary(data?.extension_settings))return json({error:'missing_extension_settings'},400);
            const patch=extensionPreferences(data.extension_settings);
            if(!Object.keys(patch).length)return json({error:'no_extension_preferences'},422);
            const receipt=await savePreferences(patch,init?.signal ?? input?.signal);
            return json(receipt,receipt.saved?200:receipt.pending?202:409);
          }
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
                !bookAvatar || (data?.file_name!==config.session && (!config.chatAlias || data?.file_name!==config.chatAlias)) ||
                data?.avatar_url!==bookAvatar ||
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
          if (path==='/api/worldinfo/list') {
            // Re-check the same native scope as updateWorldInfoList. Listing
            // does not change the editor selection or the chat binding.
            const selection=characterRevision;
            const current=await readCatalog();
            if (!Array.isArray(current?.names) || selection!==characterRevision)
              return json({error:'catalog_changed'},409);
            return json([...new Set(current.names.filter(name=>typeof name==='string' && name))]
              .sort((a,b)=>a.localeCompare(b)).map(name=>({file_id:name,name,extensions:{}})));
          }
          if (!data?.name || typeof data.name!=='string') return json({error:'name'},400);
          if (path==='/api/worldinfo/delete') {
            return await deleteWorldInfo(data.name)?json({ok:true}):json({error:'not_deleted'},403);
          }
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
          // Extensions choose event and macro contracts from the ST API level.
          // This local read identifies the adapter, never a remote server build.
          if (route==='/version' && !extrasOnly) {
            const method=String(init?.method ?? input?.method ?? 'GET').toUpperCase();
            const signal=init?.signal ?? input?.signal;
            if (signal?.aborted) return Promise.reject(new DOMException('Aborted','AbortError'));
            const payload={pkgVersion:'1.19.1',agent:'YueJing',compatibility:true};
            const read=method==='GET' || method==='HEAD';
            return Promise.resolve(new Response(method==='HEAD'?null:JSON.stringify(read?payload:{error:'method'}),
              {status:read?200:405,headers:{'Content-Type':'application/json','X-Yuejing-Scope':'tavern-api'}}));
          }
          if (/^\/api\/tokenizers\/(?:openai|gpt2)\/(?:encode|decode|count)$/.test(route)) {
            const model=new URL(local,'https://localhost/').searchParams.get('model') ?? undefined;
            return localRequest(route,input,init,model);
          }
          if(route==='/api/settings/save' && !extrasOnly) {
            const signal=init?.signal ?? input?.signal;
            if(!signal)return localRequest(route,input,init);
            if(signal.aborted)return Promise.reject(abortError());
            return new Promise((resolve,reject)=>{
              const cancel=()=>reject(abortError());
              signal.addEventListener('abort',cancel,{once:true});
              // Once sent, the native receipt still owns the durable result.
              localRequest(route,input,init).then(resolve,reject).finally(()=>signal.removeEventListener('abort',cancel));
            });
          }
          if (['/api/worldinfo/list','/api/worldinfo/get','/api/worldinfo/edit','/api/worldinfo/delete','/api/chats/get','/api/chats/group/get',
               '/api/backends/chat-completions/status','/api/settings/get'].includes(route))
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
          return new Prompt({...prompt,content});
        },
        isValidName(name){return typeof name==='string' && /^[a-zA-Z0-9_]{1,64}$/.test(name);},
        sanitizeName(name){return String(name).replace(/[^a-zA-Z0-9_]/g,'_').slice(0,64);},
        async tryGenerate() {return Generate('quiet',{},true);},
        setChatCompletion(completion) {
          this.messages=completion.getMessages();
          this.overriddenPrompts=[...(completion.getOverriddenPrompts?.() ?? [])];
          this.estimatedTokens=this.messages.getTokens();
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
        window.__yjExtensionPreferences=()=>extensionPreferences(settings);
      }
      function extensionPreferences(input) {
        const data={...input,variables:{...input.variables}};
        delete data.preset_allowed_regex;
        delete data.regexBinding_scriptId;
        delete data.apiUrl;
        delete data.apiKey;
        delete data.variables.global;
        if (!Object.keys(data.variables).length) delete data.variables;
        if(config.hostPreferences) {
          for(const key of ['LittleWhiteBox','xiaobai_ext','connectionManager']) {
            if(!dictionary(data[key]))continue;
            const values={...data[key]};
            if(key==='connectionManager')delete values.profiles;
            else {
              delete values.tasksEnabled;
              delete values.presetTasks;
              if(key==='xiaobai_ext')delete values.scheduledTasks;
            }
            data[key]=values;
          }
        }
        return data;
      }
      const preferenceWrites=new Set(), waitingPreferences=new Set();
      let lastPatch=null;
      // Snapshot only paths in the POST. Arrays are one setting, just like
      // native conflict detection. A neighbouring edit is independent.
      function patchBase(current,patch) {
        const base=Object.create(null);
        for(const [key,value] of Object.entries(patch)) {
          if(!usableKey(key))continue;
          const old=current[key];
          base[key]=dictionary(value) && dictionary(old)?patchBase(old,value):copy(old);
        }
        return base;
      }
      function acceptPatch(target,base,patch,paths) {
        for(const [key,value] of Object.entries(patch)) {
          if(!usableKey(key) || (dictionary(paths) && !own(paths,key)))continue;
          const current=target[key], old=base[key];
          if(dictionary(value) && dictionary(current) && (dictionary(old) || old===undefined))
            acceptPatch(current,old || {},value,paths?.[key]);
          else if(sameJSON(old,current))target[key]=copy(value);
        }
      }
      let notifyingSettings=false;
      function savePreferences(patch,signal) {
        const failed={scope:'extension_settings',saved:false,pending:false};
        if(readOnlyHistory)return Promise.resolve(failed);
        const notify=!patch && !notifyingSettings;
        const earlier=lastPatch;
        const write=(async()=>{
          try {
            const data=patch || extensionPreferences(settings);
            // A subsequent save may have been requested before an earlier
            // POST came back. Carry its accepted values into the queued
            // snapshot, but never include edits made after this request.
            const snapshot=patch?patchBase(settings,patch):earlier?copy(data):data;
            if(earlier) {
              const request={snapshot,patch};
              waitingPreferences.add(request);
              await earlier;
              waitingPreferences.delete(request);
            }
            if(signal?.aborted)return failed;
            const result=await call({type:'syncExtensionSettings',data:patch || snapshot,patch:!!patch});
            const saved=result?.saved===true;
            const pending=!saved && result?.pending===true;
            if(patch && (saved || pending)) {
              acceptPatch(settings,snapshot,patch);
              for(const next of waitingPreferences)acceptPatch(next.snapshot,snapshot,patch,next.patch);
            }
            return {...failed,saved,pending};
          } catch (_) {report('storage','host');return failed;}
        })();
        if(patch)lastPatch=write;
        preferenceWrites.add(write);
        write.finally(()=>{preferenceWrites.delete(write);if(lastPatch===write)lastPatch=null;});
        if(!notify)return write;
        return write.then(async receipt=>{
          // A listener can save in turn. Its write still gets a receipt,
          // but must not recurse into its own SETTINGS_UPDATED delivery.
          if(receipt.saved && !notifyingSettings) {
            notifyingSettings=true;
            try {await events.emit(types.SETTINGS_UPDATED);} finally {notifyingSettings=false;}
          }
          return receipt;
        });
      }
      // A native dismissal owns the saves already requested, not a future
      // timer, a generation or an extension's SETTINGS_UPDATED promise.
      Object.defineProperty(window,'__yjFinishPreferences',{value:async()=>{
        await Promise.resolve();
        const sync=queuedPresetSync;
        await Promise.all([presetWrite,...preferenceWrites]);
        await sync?.receipt;
      }});
      // Keep module imports and getContext on the same page-owned values.
      // In particular a variable write must be visible to both APIs before
      // the next microtask without replacing an unrelated global key.
      const usableKey=key=>typeof key==='string' && key.length && !['__proto__','prototype','constructor'].includes(key);
      const fieldName=(name,args)=>String(args?.key ?? name ?? '');
      function typedVariable(type,name,args) {
        const prop=fieldName(name,args);
        if (!usableKey(prop)) return '';
        const all=unscoped.getVariables({type});
        let value=own(all,prop)?all[prop]:prop.includes('.')?unscoped.getVariable(prop,{type}):undefined;
        if(args?.index!==undefined) {
          const index=String(args.index);
          if(!usableKey(index)) return '';
          try {
            const parsed=typeof value==='string'?JSON.parse(value):value;
            value=own(parsed,index)?parsed[index]:undefined;
            if(value===null)return 'null';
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
          if(Array.isArray(owner) && Number(index)>owner.length)throw new Error('Index beyond current list');
          let item=value;
          switch(args.as){
            case 'int':case 'float':case 'number':
              item=args.as==='int'?parseInt(value,10):args.as==='float'?parseFloat(value):Number(value);
              if(!Number.isFinite(item))throw new Error('Invalid number');
              break;
            case 'bool':case 'boolean':item=/^(?:true|1|yes|on)$/i.test(value);break;
            case 'string':case 'str':item=String(value);break;
            case 'null':item=null;break;
            case 'list':case 'array':case 'object':case 'dictionary':case 'dict':
              item=typeof value==='string'?JSON.parse(value):value;
              if(!item || typeof item!=='object' || (['list','array'].includes(args.as) && !Array.isArray(item)))throw new Error('Invalid collection');
              break;
          }
          owner[index]=item;
          all[key]=JSON.stringify(owner);
        }
        unscoped.replaceVariables(all,{type});
        return value;
      }
      function resolveVariable(name,scope){
        if(scope?.existsVariable?.(name))return scope.getVariable(name);
        for(const api of [variables.local,variables.global])if(api.has(name))return api.get(name);
        return name;
      }
      function parseBooleanOperands(args){
        const operand=value=>{
          if(value===undefined || value==='')return value;
          if(typeof value==='string' && value.trim() && Number.isFinite(Number(value)))return Number(value);
          return resolveVariable(String(value),args._scope)??'';
        };
        return {a:operand(args.a??args.left??args.first??args.x),b:operand(args.b??args.right??args.second??args.y),rule:args.rule};
      }
      function evalBoolean(rule,a,b){
        if(a===undefined)throw new Error('Missing operand');
        if(b===undefined){
          if(rule!==undefined && rule!=='not')throw new Error('Missing right operand');
          const truth=!!a && !/^(?:0|false|no|off)$/i.test(String(a));
          return rule==='not'?!truth:truth;
        }
        if(typeof a==='number' && typeof b==='number'){
          if(rule==='gt')return a>b;
          if(rule==='gte')return a>=b;
          if(rule==='lt')return a<b;
          if(rule==='lte')return a<=b;
        }
        const left=stringify(a).toLowerCase(),right=stringify(b).toLowerCase();
        switch(rule??'eq'){
          case 'eq':return left===right;
          case 'neq':return left!==right;
          case 'in':return left.includes(right);
          case 'nin':return !left.includes(right);
          default:throw new Error('Invalid comparison');
        }
      }
      function getVariableMacros(){
        return ['local','global'].flatMap(scope=>['set','add','inc','dec','get'].map(action=>{
          const suffix=scope==='local'?'var':'globalvar',binary=action==='set'||action==='add';
          const regex=new RegExp('[{][{]'+action+suffix+'::'+(binary?'([^:}]+)::([^}]*)':'([^}]+)')+'[}][}]','gi');
          return {regex,replace:(_,name,value)=>{
            const api=variables[scope],key=name.trim();
            if(!binary)return api[action](key);
            api[action](key,value);
            return '';
          }};
        }));
      }
      const variableModule={resolveVariable,getVariableMacros,parseBooleanOperands,evalBoolean};
      for(const [type,word] of [['local','Local'],['global','Global']]){
        const api=variables[type];
        for(const [method,action] of Object.entries({get:'get',set:'set',add:'add',exists:'has',increment:'inc',decrement:'dec'}))
          variableModule[method+word+'Variable']=api[action];
        variableModule['delete'+word+'Variable']=key=>{api.del(key);return '';};
      }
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
      // One object graph per preparation. Identifiers and token estimates
      // stay available for inspection but are not sent as model parameters.
      class Prompt {
        constructor(fields={}) {
          for(const key of ['identifier','role','content','name','system_prompt','position','enabled',
            'injection_position','injection_depth','forbid_overrides','marker'])
            this[key]=fields[key];
          this.extension=fields.extension ?? false;
          this.injection_order=fields.injection_order ?? 100;
          this.injection_trigger=Array.isArray(fields.injection_trigger)?fields.injection_trigger.slice():[];
        }
      }
      function localAttachment(value,kind) {
        if(!window.__stUtilsModule.isDataURL(value) ||
           !value.toLowerCase().startsWith('data:'+kind+'/') || value.endsWith(','))
          throw new TypeError('Only local '+kind+' data URLs can be attached');
        return value;
      }
      class Message {
        static tokensPerImage=85;
        constructor(role,content,identifier) {
          this.role=role || 'system';
          this.content=Array.isArray(content)?copy(content):content;
          this.identifier=identifier;
          this.tokens=0;
          this.name=undefined;
          this.signature=this.reasoning=this.tool_call=null;
        }
        static async createAsync(role,content,identifier) {
          const entry=new Message(role,content,identifier);
          if(entry.content)entry.recount();
          return entry;
        }
        static fromPromptAsync(prompt) {
          return Message.createAsync(prompt.role,prompt.content,prompt.identifier);
        }
        recount() {
          const multipart=Array.isArray(this.content);
          const content=multipart?this.content.filter(part=>part?.type==='text').map(part=>part.text).join(''):this.content;
          const payload=this.tool_calls?{role:this.role,tool_calls:this.tool_calls}:{role:this.role,content};
          if(this.name)payload.name=this.name;
          if(this.reasoning)payload.reasoning=this.reasoning;
          this.tokens=estimateCount(payload);
          if(multipart)this.tokens+=this.attachmentTokens ??
            this.content.filter(part=>part?.type==='image_url').length*Message.tokensPerImage;
        }
        getTokens(){return this.tokens;}
        async setName(name) {
          this.name=name;
          this.recount();
        }
        async setToolCalls(invocations,includeSignature,includeReasoning=false) {
          this.tool_calls=invocations.map(item=>{
            const call={type:'function',id:item.id,function:{name:item.name,arguments:copy(item.parameters)}};
            if(includeSignature && item.signature)call.signature=item.signature;
            return call;
          });
          this.reasoning=includeReasoning?invocations.find(item=>typeof item.reasoning==='string' && item.reasoning)?.reasoning || null:null;
          this.recount();
        }
        ensureContentIsArray() {
          if(!Array.isArray(this.content))
            this.content=typeof this.content==='string'?[{type:'text',text:this.content}]:[];
          return this.content;
        }
        async getImageTokenCost(dataURL,quality) {
          if(quality==='low')return Message.tokensPerImage;
          const {width,height}=await window.__stUtilsModule.getImageSizeFromDataURL(localAttachment(dataURL,'image'));
          if(!(width>0 && height>0))throw new Error('Image has no size');
          if(quality==='auto' && Math.max(width,height)<=512)return Message.tokensPerImage;
          const tiles=dimension=>Math.ceil(Math.round(dimension*768/Math.min(width,height))/512);
          return Message.tokensPerImage+170*tiles(width)*tiles(height);
        }
        async addImage(dataURL) {
          const url=localAttachment(dataURL,'image'),detail=chatSettings().inline_image_quality || 'auto';
          const cost=await this.getImageTokenCost(url,detail).catch(()=>Message.tokensPerImage);
          this.ensureContentIsArray().push({type:'image_url',image_url:{url,detail}});
          this.attachmentTokens=(this.attachmentTokens || 0)+cost;
          this.tokens+=cost;
        }
        async addTimedMedia(kind,value) {
          const url=localAttachment(value,kind);
          const element=document.createElement(kind);
          const duration=await new Promise((resolve,reject)=>{
            element.preload='metadata';
            element.onloadedmetadata=()=>resolve(element.duration);
            element.onerror=()=>reject(new Error('Could not decode local '+kind));
            element.src=url;
          });
          if(!Number.isFinite(duration) || duration<0)throw new Error('Unknown media duration');
          const cost=Math.ceil(duration)*(kind==='audio'?32:263);
          const key=kind+'_url',source={url};
          if(kind==='video')source.detail=chatSettings().inline_image_quality || 'auto';
          this.ensureContentIsArray().push({type:key,[key]:source});
          this.attachmentTokens=(this.attachmentTokens || 0)+cost;
          this.tokens+=cost;
        }
        addAudio(value){return this.addTimedMedia('audio',value);}
        addVideo(value){return this.addTimedMedia('video',value);}
      }
      class MessageCollection {
        constructor(identifier,...items) {
          this.identifier=identifier;
          this.collection=[];
          for(const item of items)this.add(item);
        }
        add(item) {
          if(!(item instanceof Message || item instanceof MessageCollection) || item===this)
            throw new TypeError('Expected a Message or nested MessageCollection');
          this.collection.push(item);
        }
        getCollection(){return this.collection;}
        getItemByIdentifier(id){return this.collection.find(item=>item?.identifier===id);}
        hasItemWithIdentifier(id){return !!this.getItemByIdentifier(id);}
        getTokens(){return this.collection.reduce((sum,item)=>sum+item.getTokens(),0);}
        flatten() {
          // Indexed inserts use prompt-order slots, including gaps.
          return this.collection.flatMap(item=>item instanceof MessageCollection?item.flatten():[item]);
        }
        getChat() {
          const rows=[];
          for(const item of this.flatten()) {
            if(!item.content && !item.tool_calls)continue;
            const row={role:item.role,content:item.content};
            for(const key of ['name','tool_calls','signature','reasoning'])if(item[key])row[key]=item[key];
            if(item.role==='tool')row.tool_call_id=item.identifier;
            rows.push(row);
          }
          return rows;
        }
        // Earlier readers of promptManager.messages saw a flat array.
        some(fn){return this.flatten().some(fn);}
        map(fn){return this.flatten().map(fn);}
        [Symbol.iterator](){return this.flatten()[Symbol.iterator]();}
      }
      class ChatCompletion {
        constructor() {
          this.messages=new MessageCollection('root');
          this.overriddenPrompts=[];
          this.loggingEnabled=false;
          this.tokenBudget=0;
        }
        getMessages(){return this.messages;}
        getChat(){return this.messages.getChat();}
        setOverriddenPrompts(ids){this.overriddenPrompts=[...(ids || [])];}
        getOverriddenPrompts(){return this.overriddenPrompts;}
        setTokenBudget(context,response) {
          this.tokenBudget=Number(context)-Number(response);
        }
        getTotalTokenCount(){return this.messages.getTokens();}
        decreaseTokenBudgetBy(tokens){this.tokenBudget-=tokens;}
        increaseTokenBudgetBy(tokens){this.tokenBudget+=tokens;}
        reserveBudget(item){this.decreaseTokenBudgetBy(typeof item==='number'?item:item.getTokens());}
        freeBudget(item){this.increaseTokenBudgetBy(typeof item==='number'?item:item.getTokens());}
        canAfford(item){return this.tokenBudget>=item.getTokens();}
        canAffordAll(items){return this.tokenBudget>=items.reduce((n,item)=>n+item.getTokens(),0);}
        checkTokenBudget(item,id) {
          if(!this.canAfford(item))throw Object.assign(new Error('Token budget exceeded for '+id),{name:'TokenBudgetExceeded'});
        }
        validateMessage(item) {
          if(!(item instanceof Message))throw new TypeError('Expected a Message');
        }
        validateMessageCollection(item) {
          if(!(item instanceof MessageCollection))throw new TypeError('Expected a MessageCollection');
        }
        has(id){return this.messages.hasItemWithIdentifier(id);}
        findMessageIndex(id) {
          const index=this.messages.collection.findIndex(item=>item?.identifier===id);
          if(index<0)throw Object.assign(new Error('Unknown message collection '+id),{name:'IdentifierNotFoundError'});
          return index;
        }
        add(group,position=null) {
          this.validateMessageCollection(group);
          this.checkTokenBudget(group,group.identifier);
          if(position==null || position===-1)this.messages.add(group);
          else this.messages.collection[position]=group;
          this.reserveBudget(group);
          return this;
        }
        insert(entry,id,position='end') {
          this.validateMessage(entry);
          this.checkTokenBudget(entry,entry.identifier);
          const list=this.messages.collection[this.findMessageIndex(id)].collection;
          if(!entry.content && !entry.tool_calls)return;
          const index=position==='start'?0:position==='end'?list.length:position;
          if(!Number.isInteger(index))throw new TypeError('Expected start, end or a message index');
          list.splice(index,0,entry);
          this.reserveBudget(entry);
        }
        insertAtStart(entry,id){this.insert(entry,id,'start');}
        insertAtEnd(entry,id){this.insert(entry,id,'end');}
        removeLastFrom(id) {
          const removed=this.messages.collection[this.findMessageIndex(id)].collection.pop();
          if(removed)this.freeBudget(removed);
        }
        async squashSystemMessages() {
          const boundaries=new Set(['newMainChat','newChat','groupNudge']);
          const adjacent=item=>item && item.role==='system' && typeof item.content==='string' &&
            !boundaries.has(item.identifier) && !item.name && !item.tool_calls;
          const output=[];
          // Count each merged block once, including long runs of world
          // entries. Preserve the pre-merge messages held by inspectors.
          let lines=[];
          function finish() {
            if(lines.length>1) {
              const first=output.at(-1);
              const merged=new Message('system',lines.join('\n'),first.identifier);
              merged.recount();
              output[output.length-1]=merged;
            }
            lines=[];
          }
          for(const entry of this.messages.flatten()) {
            if(entry.role==='system' && !entry.content && !entry.tool_calls)continue;
            if(adjacent(entry)) {
              if(!lines.length)output.push(entry);
              lines.push(entry.content);
            } else {
              finish();
              output.push(entry);
            }
          }
          finish();
          this.messages.collection=output;
        }
        enableLogging(){this.loggingEnabled=true;}
        disableLogging(){this.loggingEnabled=false;}
        log(text){if(this.loggingEnabled)window.console?.debug?.('[ChatCompletion]',text);}
      }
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
      // Imported tags belong to this branch. Keep the card projection and
      // shared extension preferences untouched, including on failed writes.
      const tagMap={}, tags=[], tagKey='yuejing_character_tags';
      let previousTags=Symbol();
      const tagOptions=Object.freeze({ASK:1,NONE:2,ALL:3,ONLY_EXISTING:4});
      const tagSources=roster.filter(entry=>entry.avatar).map(({avatar,row})=>({
        avatar,names:Array.isArray(row.tags)?row.tags.slice():[]
      }));
      const tagNames=values=>Array.isArray(values)?values.filter(t=>typeof t==='string' && t.trim()).map(t=>t.trim()):[];
      refreshBranchTags=data=>{
        const index=new Map(), saved=data?.[tagKey];
        if(sameJSON(previousTags,saved))return;
        previousTags=copy(saved);
        tags.length=0;
        for(const key of Object.keys(tagMap))delete tagMap[key];
        for(const {avatar,names} of tagSources) {
          const ids=new Set(), extra=dictionary(saved) && own(saved,avatar)?saved[avatar]:[];
          for(const name of tagNames(names).concat(tagNames(extra))) {
            const key=name.toLowerCase();
            if(!index.has(key)) {
              const tag={id:name,name,folder_type:'NONE',sort_order:tags.length+1,
                is_hidden_on_character_card:false,color:'',color2:''};
              tags.push(tag);
              index.set(key,tag);
            }
            ids.add(index.get(key).id);
          }
          Object.defineProperty(tagMap,avatar,{value:[...ids],enumerable:true,configurable:true,writable:true});
        }
      };
      refreshBranchTags(checkpoint.data);
      async function importTags(character,{importSetting=null}={}) {
        const option=importSetting ?? powerUser.tag_import_setting ?? tagOptions.ASK;
        if(option===tagOptions.NONE)return;
        if(!Object.values(tagOptions).includes(option))throw new Error('Invalid tag import mode');
        const avatar=character?.avatar, speaker=rosterMember(chid);
        const revision=checkpoint.revision, owner=characterRevision;
        const active=()=>speaker && avatar && speaker.avatar===avatar && hasBoundCharacterSelection() &&
          !readOnlyHistory && !config.manual && !!config.session && revision && revision===checkpoint.revision &&
          owner===characterRevision && !metadataWrite && !transcriptSaving && !queuedMetadata;
        if(!active())throw new Error('Tag import requires the current speaker and branch');
        const existing=new Map(tags.map(tag=>[tag.name.toLowerCase(),tag]));
        const names=new Map();
        for(const name of tagNames(character.tags)) {
          if(name==='ROOT' || name==='TAVERN')continue;
          const key=name.toLowerCase(), match=existing.get(key);
          if(match ? tagMap[avatar]?.includes(match.id) : option===tagOptions.ONLY_EXISTING)continue;
          if(!names.has(key))names.set(key,match?.name || name);
        }
        if(!names.size)return;
        const added=[...names.values()];
        if(option===tagOptions.ASK) {
          if(typeof helper.callGenericPopup!=='function')throw new Error('Tag confirmation is unavailable');
          const answer=await helper.callGenericPopup(htmlEscape(added.join('、')),popupTypes.CONFIRM,'',
            {title:'导入本局角色标签',okButton:'导入',cancelButton:'取消'});
          if(answer!==true && answer!==popupResults.AFFIRMATIVE)return;
        }
        if(!active())throw new Error('Tag selection changed');
        const saved=checkpoint.data[tagKey];
        if((saved!==undefined && !dictionary(saved)) || !sameJSON(metadata[tagKey],saved))
          throw new Error('Tag metadata changed');
        const prior=saved && own(saved,avatar)?tagNames(saved[avatar]):[];
        const desired={...saved,[avatar]:prior.concat(added)};
        metadata[tagKey]=desired;
        if(!await queueMetadata(false) || !sameJSON(checkpoint.data[tagKey],desired))
          throw new Error('Tags were not saved');
        refreshBranchTags(checkpoint.data);
        return true;
      }
      const getTagKeyForEntity=value=>{
        if(value===groupId && groupId)return groupId;
        if(value?.avatar && own(tagMap,value.avatar))return value.avatar;
        return getCharacter(value?.id??value)?.avatar;
      };
      const findChar=({name=null,allowAvatar=true,insensitive=true,filteredByTags=null,preferCurrentChar=true}={})=>{
        const matches=c=>(!name || (allowAvatar && name===c.avatar) ||
          (insensitive ? String(c.name).localeCompare(String(name),undefined,{sensitivity:'base'})===0 : c.name===name)) &&
          (!filteredByTags || filteredByTags.every(t=>tagMap[c.avatar]?.includes(t) || c.tags?.includes(t)));
        const current=selectedCharacter();
        return preferCurrentChar && current && matches(current) ? current : characters.find(matches);
      };
      const messageTime=value=>new Date(value??Date.now()).toISOString();
      // An extension cannot query the persona library. The native panel
      // supplies a one-page selection, with no stable IDs or actual files.
      types.PERSONA_CHANGED='persona_changed';
      let personaGrant=null;
      const currentUserAvatar=()=>personaGrant?.active || '';
      const currentUserName=()=>confirmedUserName ?? personaGrant?.committed?.name ?? getContext().name1;
      function receiveSharedPersonas(projection) {
        characterRevision++;
        personaGrant=null;
        powerUser.personas=Object.create(null);
        powerUser.persona_descriptions=Object.create(null);
        if (!characterPageRetired && !config.manual && config.session && !readOnlyHistory && projection?.grant && Array.isArray(projection.users)) {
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
        characterRevision++;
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
      // Interactive extension panels use the real jQuery toast objects so
      // close handlers, progress updates and explicit clear/remove keep working.
      // A background task still needs the app's native notice bridge.
      const toastUI=window.__yjToastUI;
      const integratedToast=window.toastr && toastUI && window.toastr!==toastUI;
      if(integratedToast) {
        for(const key of ['clear','remove','subscribe','getContainer'])
          if(typeof toastUI[key]==='function')window.toastr[key]=toastUI[key].bind(toastUI);
        Object.defineProperty(window.toastr,'options',{configurable:true,enumerable:true,
          get:()=>toastUI.options,set:value=>{toastUI.options=value;}});
        Object.assign(window.toastr,{version:toastUI.version});
        onPanelDismiss.add(()=>toastUI.remove());
      }
      // Some extensions include the entire returned address in a toast.
      // Strip inline image bytes before that text reaches the native UI.
      if (window.toastr) for (const kind of ['info','success','warning','error']) {
        const notify=window.toastr[kind];
        if (typeof notify!=='function') continue;
        window.toastr[kind]=function(message,...rest) {
          const text=typeof message!=='string'?message:
            message.replace(/data:image\/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+/gi,'[图片数据已省略]');
          if(integratedToast && panelPresented && typeof toastUI[kind]==='function')
            return toastUI[kind](text,...rest);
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
      function publishPresetRegex(live) {
        if(!dictionary(live))return;
        if(hasPresetRegex()) {
          live.extensions ??= {};
          // Use the same JSON representation as getPreset, including when
          // optional fields are absent, so receipts compare like with like.
          live.extensions.regex_scripts=copy(getScriptsByType(scriptTypes.PRESET));
        } else if(dictionary(live.extensions))delete live.extensions.regex_scripts;
      }
      function nativeRegexPermission() {
        return true;
      }
      publishScopedCopy();
      async function saveScriptsByType(scripts,kind) {
        if (readOnlyHistory) rejectRewindEdit();
        if (kind===scriptTypes.GLOBAL && globalRevision && Array.isArray(scripts)) {
          await replaceTavernRegexes(scripts,{scope:'global'});
          return;
        }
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
        const requested=scopeName(opts);
        const target=(requested==='all' && globalRevision)?'global':requested;
        if(target!=='session' && target!=='global')throw new Error('Choose the session or global regex list to make changes');
        const effectiveOpts=target===requested?opts:{...(typeof opts==='object'&&opts?opts:{}),scope:target};
        const current=getTavernRegexes(effectiveOpts);
        return replaceTavernRegexes((await fn(current))??current,effectiveOpts);
      }
      const contextualRegex={updateTavernRegexesWith};
      Object.assign(helper,contextualRegex);
      Object.assign(window,contextualRegex);
      Object.assign(window.__stRegexModule,{SCRIPT_TYPES:scriptTypes,SCRIPT_TYPE_UNKNOWN:-1,getRegexScripts,
        getScriptsByType,isScopedScriptsAllowed,allowScopedScripts,saveScriptsByType,runRegexScript,
        isPresetScriptsAllowed,allowPresetScripts:nativeRegexPermission,disallowPresetScripts:nativeRegexPermission});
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
        const script=scriptGeneration, raw=rawControllers.size>0;
        for(const controller of rawControllers)controller.abort();
        script?.controller.abort();
        const bound=externalController;
        externalController=null;
        bound?.abort();
        if(script)return true;
        return !!streamingProcessor?.onStopStreaming() || !!helper.stopGeneration?.() || !!bound || raw;
      }
      const setExternalAbortController=controller=>{
        if(controller!=null && typeof controller.abort!=='function')throw new Error('Expected an AbortController');
        externalController=controller;
      };
      const popupTypes=window.POPUP_TYPE || {TEXT:1,CONFIRM:2,INPUT:3,DISPLAY:4,CROP:5};
      const popupResults={AFFIRMATIVE:1,NEGATIVE:0,CANCELLED:null};
      for(let i=1;i<=9;i++)popupResults['CUSTOM'+i]=1000+i;
      const chatSettings=()=>getContext().chatCompletionSettings || window.__stOpenAIModule?.oai_settings || {};
      // Only the current page's projection is available. Never look up
      // removed chat rows, other characters' thoughts or proxy credentials.
      function setOpenAIMessages(rows) {
        const state=chatSettings(), speaker=currentCharacterName(), user=getContext().name1;
        const source=state.chat_completion_source, model=getChatCompletionModel(state);
        const mode=state.names_behavior ?? 0, output=[];
        for(let index=rows.length-1;index>=0;index--) {
          const entry=rows[index];
          if(!entry || entry.hidden || entry.is_hidden || entry.extra?.[Symbol.for('ignore')])continue;
          const extra=entry.is_hearing_projection?{}:entry.extra || {};
          const narrator=extra.type==='narrator';
          const role=narrator?'system':entry.is_user?'user':'assistant';
          if(typeof entry.mes!=='string')throw new TypeError('Expected a text chat message');
          const name=entry.name;
          const showName=mode===2?!narrator:mode===0 && name!==user && (groupId || entry.force_avatar && !narrator);
          const content=(showName && name?name+': ':'')+entry.mes.replace(/\r/g,'');
          const media=Array.isArray(extra.media)?copy(extra.media):undefined;
          const same=source && model && source===extra.api && model===extra.model && (!groupId || name===speaker);
          const invocations=Array.isArray(extra.tool_invocations)?copy(extra.tool_invocations):undefined;
          if(!same && invocations)for(const item of invocations) {
            delete item.reasoning;
            delete item.signature;
          }
          output.push({name,role,content,media,invocations,mediaDisplay:getMediaDisplay(entry),
            mediaIndex:getMediaIndex(entry),
            signature:same?extra.reasoning_signature:null,reasoning:same?String(extra.reasoning ?? ''):''});
        }
        return output;
      }
      function setOpenAIMessageExamples(blocks) {
        return blocks.map(block=>parseExampleIntoIndividual(block.replace(/<START>/i,'{Example Dialogue:}')));
      }
      function setupChatCompletionPromptManager() {
        // Initialisation already binds the active projection. Calling this
        // once per history row must not save settings or start a preview.
        return window.__stOpenAIModule.promptManager ?? promptFacade;
      }
      const ephemeralStops=new Set();
      function addEphemeralStoppingString(value) {
        if(typeof value==='string' && value)ephemeralStops.add(value);
      }
      function flushEphemeralStoppingStrings(){ephemeralStops.clear();}
      function getCustomStoppingStrings(limit) {
        let permanent;
        try {permanent=JSON.parse(powerUser.custom_stopping_strings || '[]');} catch {permanent=[];}
        const values=Array.isArray(permanent)?permanent.filter(value=>typeof value==='string' && value):[];
        const expanded=powerUser.custom_stopping_strings_macro?values.map(value=>baseChatReplace(value)):values;
        const combined=expanded.concat(Array.from(ephemeralStops));
        return limit>0?combined.slice(0,limit):combined;
      }
      function getStreamingReply(chunk,state={},options={}) {
        const active=chatSettings();
        const source=options.chatCompletionSource ?? active.chat_completion_source;
        const show=options.overrideShowThoughts ?? active.show_thoughts;
        const text=value=>typeof value==='string'?value:'';
        const thought=value=>{
          if(show && text(value))state.reasoning=(state.reasoning || '')+value;
        };
        const image=url=>{
          if(window.__stUtilsModule.isDataURL(url) && /^data:image\//i.test(url))(state.images ??= []).push(url);
        };
        if(source==='claude') {
          thought(chunk?.delta?.thinking);
          return text(chunk?.delta?.text);
        }
        if(source==='cohere') {
          const message=chunk?.delta?.message;
          return text(message?.content?.text) || text(message?.tool_plan);
        }
        if(source==='makersuite' || source==='vertexai') {
          let answer='';
          for(const part of chunk?.candidates?.[0]?.content?.parts || []) {
            if(part.thoughtSignature && typeof part.text==='string')state.signature=part.thoughtSignature;
            if(part.thought)thought(part.text);
            else {
              answer+=text(part.text);
              if(part.inlineData)image('data:'+part.inlineData.mimeType+';base64,'+part.inlineData.data);
            }
          }
          return answer;
        }
        const choice=chunk?.choices?.[0],delta=choice?.delta,message=choice?.message;
        const answer=delta?.content ?? message?.content ?? choice?.text;
        if(source==='openrouter') {
          thought(delta?.reasoning ?? delta?.reasoning_content ?? message?.reasoning ?? message?.reasoning_content);
          for(const item of delta?.images || [])if(item?.type==='image_url')image(item.image_url?.url);
          for(const part of [delta,message])for(const detail of part?.reasoning_details || []) {
            if(detail?.type!=='reasoning.encrypted' || !detail.data)continue;
            const key=detail.id;
            if(key && !usableKey(key))continue;
            if(key)(state.toolSignatures ??= Object.create(null))[key]=detail.data;
            if(!/^(?:tool|call)_/.test(key))state.signature=detail.data;
          }
        } else if(source==='mistralai' && Array.isArray(answer)) {
          for(const part of answer)for(const item of part.thinking || [])thought(item.text);
          return answer.map(part=>text(part.text)).join('');
        } else if(source==='deepseek' || source==='xai')thought(delta?.reasoning_content);
        else if(source!=='openai')thought(delta?.reasoning_content ?? delta?.reasoning);
        return text(answer);
      }
      function tryParseStreamingError(response,line,{quiet=false}={}) {
        // The caller owns HTTP failure and stream cancellation. A notice
        // must never contain the response, flagged input or transport data.
        if(quiet)return;
        let payload;
        try {payload=JSON.parse(line);} catch {return;}
        if(!payload?.error && !payload?.detail && !payload?.message && !payload?.quota_error)return;
        const status=Number.isInteger(response?.status) && response.status>=400?' (HTTP '+response.status+')':'';
        const reason=payload.quota_error?'模型服务额度不足':
          textMentionsModeration(payload.error)?'模型服务拒绝了本次内容':'模型服务返回错误';
        window.toastr?.error?.(reason+status);
      }
      function textMentionsModeration(error) {
        return typeof error?.message==='string' && error.message.includes('requires moderation');
      }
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
          lastchatmessage:type==='continue'?String(input.cyclePrompt??'').trim():input.cyclePrompt};
        const expand=(value,original='')=>String(value??'').replace(/\{\{(user|char|persona|(?:char)?(?:description|scenario|personality)|lastChatMessage|original)\}\}/gi,
          (_,key)=>key.toLowerCase()==='original'?original:String(variables[key.toLowerCase().replace(/^char(?=.)/,'')]??''));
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
        const row=(role,content,identifier,name)=>{
          if(typeof content!=='string')throw new TypeError('Expected a text prompt');
          const message=new Message(asRole(role),content,identifier);
          if(name)message.name=promptFacade.sanitizeName(name);
          if(content || name)message.recount();
          return message;
        };
        const history=(input.messages || []).map((value,index)=>{
          if(!value?.role || value.tool_calls || value.function_call || value.invocations?.length || value.media?.length)
            throw new Error('Only text history is supported');
          if(typeof value.content!=='string')throw new TypeError('Expected a text prompt');
          const prompt={...value,identifier:'chatHistory-'+(input.messages.length-index)};
          const preparedRow=manager.preparePrompt?.(prompt) ?? prompt;
          return row(preparedRow.role,preparedRow.content,prompt.identifier,state.names_behavior===1?preparedRow.name:null);
        });
        const templates=new Map((prepared ?? state.prompts).map(p=>[p.identifier,p]));
        const positions=[], depthRows=[], lead=[], follow=[], tail=[];
        const depth=(item,content,priority)=>{
          const at=Number(item.depth??item.injection_depth??0);
          if(!Number.isSafeInteger(at) || at<0 || !Number.isFinite(priority))throw new Error('Invalid prompt depth or order');
          depthRows.push({at,priority,role:asRole(item.role),content,identifier:item.identifier});
        };
        const injections=input.extensionPrompts ?? extensionPrompts;
        for(const [identifier,item] of Object.entries(injections)){
          if(!item?.value || item.position===promptTypes.NONE)continue;
          if(typeof item.filter==='function' && !await item.filter())continue;
          if(item.position===promptTypes.IN_CHAT || item.position==='in_chat')depth({...item,identifier},item.value,100);
          else if(item.position===promptTypes.BEFORE_PROMPT || item.position==='before_prompt')lead.push(row(item.role,item.value,identifier));
          else if(item.position===promptTypes.IN_PROMPT || item.position==='after_prompt')follow.push(row(item.role,item.value,identifier));
        }
        const add=(list,id,content,role='system')=>{if(content)list.push(row(role,content,id));};
        const seen=new Set(),overrides=new Set(collection?.overriddenPrompts || []);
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
          if(override)overrides.add(id);
          add(block,id,content,template.role);
          if(id==='main')block.push(...follow);
          if(template.injection_position===promptPositions.ABSOLUTE){
            for(const value of block)depth({...template,role:value.role,identifier:value.identifier},value.content,Number(template.injection_order??100));
          } else positions.push(...block);
        }
        if(input.bias)add(positions,'bias',expand(input.bias),'assistant');
        if(type==='impersonate')add(tail,'impersonate',expand(state.impersonation_prompt));
        add(tail,'quietPrompt',expand(input.quietPrompt));
        const continuation=[];
        if(type==='continue' && state.continue_prefill && history.length){
          // The reply being extended is a reserved control message. Its
          // placement precedes depth calculations and cannot trigger a
          // synthetic user row for its own assistant prefix.
          const prior=history.shift();
          const prefix=prior.role==='assistant' && state.chat_completion_source==='claude'?
            expand(state.assistant_prefill):'';
          tail.push(row(prior.role,[prefix,prior.content].filter(Boolean).join('\n\n'),'continuePrefill',prior.name));
        }
        const examples=[];
        if(positions.includes('dialogueExamples'))for(const values of input.messageExamples || []){
          if(!Array.isArray(values))throw new TypeError('Expected blocks of dialogue examples');
          if(!values.length)continue;
          const block=[];
          add(block,'newChat',expand(state.new_example_chat_prompt));
          for(const [index,value] of values.entries())
            block.push(row('system',value.content,'dialogueExamples '+examples.length+'-'+index,value.name));
          examples.push(block);
        }
        // The API supplies newest-first history. Attach depth N immediately
        // before the last N messages, without iterating through empty depths.
        const historyStart=[], historyEnd=[], recent=[];
        if(positions.includes('chatHistory')){
          add(historyStart,'newMainChat',expand(groupId?state.new_group_chat_prompt:state.new_chat_prompt));
          if(groupId && type!=='impersonate')add(historyEnd,'groupNudge',expand(state.group_nudge_prompt));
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
            recent.push(row(injected.role,injected.content,injected.identifier));
          }
          while(cursor<history.length)recent.push(history[cursor++]);
          if(type==='continue' && input.cyclePrompt && !state.continue_prefill){
            // Preserve injection depths, then move the newest actual reply
            // and its nudge out of the history available for truncation.
            const prior=history.find((_,i)=>!input.messages[i].injected);
            if(prior)continuation.push(...recent.splice(recent.indexOf(prior),1));
            add(continuation,'continueNudge',expand(state.continue_nudge_prompt));
            if(continuation.length)positions.push('continueNudge');
          }
        } else if(history.length)throw new Error('Chat history is disabled in the active prompt order');
        const cost=items=>items.reduce((sum,value)=>sum+(value instanceof Message?value.getTokens():estimateCount(value)),0);
        const windowSize=Number(state.openai_max_context), reserve=Number(state.openai_max_tokens);
        const completion=new ChatCompletion();
        completion.setTokenBudget(windowSize>0?windowSize:Infinity,reserve>0?reserve:0);
        completion.setOverriddenPrompts(overrides);
        completion.reserveBudget(cost(positions.filter(item=>typeof item!=='string'))+cost(historyStart)+
          cost(historyEnd)+cost(continuation)+cost(tail));
        if(completion.tokenBudget<0)throw new Error('Estimated mandatory prompts exceed the context window');
        const kept=[], dialogue=[];
        const keepHistory=async()=>{
          // Inspect the newest history row after injections, before trimming.
          // This literal belongs only to this prompt, ahead of any group nudge.
          const text=state.send_if_empty;
          if(recent[0]?.role==='assistant' && typeof text==='string' && text){
            const replacement=await Message.createAsync('user',text,'emptyUserMessageReplacement');
            if(completion.canAfford(replacement)){
              completion.reserveBudget(replacement);
              historyEnd.unshift(replacement);
            }
          }
          for(const message of recent){
            if(!completion.canAfford(message))break;
            completion.reserveBudget(message);
            kept.push(message);
          }
        };
        const keepExamples=()=>{
          for(const block of examples){
            if(!completion.canAffordAll(block))break;
            for(const message of block){
              completion.reserveBudget(message);
              dialogue.push(message);
            }
          }
        };
        if(powerUser.pin_examples){keepExamples();await keepHistory();}else{await keepHistory();keepExamples();}
        for(const item of positions.concat(tail)) {
          const block=new MessageCollection(typeof item==='string'?item:item.identifier);
          const entries=item==='chatHistory'?historyStart.concat(kept.reverse(),historyEnd):
            item==='dialogueExamples'?dialogue:item==='continueNudge'?continuation:[item];
          for(const entry of entries)block.add(entry);
          // Convert the tentative reservation to the real collection debit.
          completion.freeBudget(block);
          completion.add(block);
        }
        manager.setChatCompletion?.(completion);
        if(!dryRun && state.squash_system_messages)await completion.squashSystemMessages();
        const ready={chat:completion.getChat(),dryRun:!!dryRun};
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
        // Manual empty submission is a proposed player message, distinct
        // from the prompt-only replacement. Keep the editor and chat intact
        // until the theater reviews and commits the proposal.
        if(mode==='normal' && payload.action==='' && !options.depth && scriptAPI.main_api==='openai'){
          const text=chatSettings().send_if_empty;
          if(typeof text==='string')payload.action=text.trim();
        }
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
          const world=lore && budget>0?await getWorldInfoPrompt(messages.map(row=>row.content),budget,dryRun,{
            trigger:mode,personaDescription:powerUser.persona_description,characterDescription:current.description,
            characterPersonality:current.personality,scenario:current.scenario
          }):{};
          assertActive();
          const prompts={...extensionPrompts};
          if (dryRun || !lore || budget<=0) composeWorldNote(prompts,world);
          for(const [i,value] of (world.worldInfoDepth || []).entries())
            prompts['__yj_world_depth_'+i]={position:promptTypes.IN_CHAT,depth:value.depth,
              role:value.role,value:value.entries.join('\n')};
          const exampleBlocks=parseMesExamples(current.mes_example);
          for (const entry of world.worldInfoExamples || []) {
            const blocks=parseMesExamples(baseChatReplace(entry.content));
            if (entry.position===0) exampleBlocks.unshift(...blocks);
            else exampleBlocks.push(...blocks);
          }
          const examples=exampleBlocks.map(text=>parseExampleIntoIndividual(text));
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
      const callPopup=(html,type,input,opts)=>contextExtras.callGenericPopup(html,type,input,opts);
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
      const samplerAliases={max_tokens:'openai_max_tokens',temperature:'temp_openai',
        top_p:'top_p_openai',top_k:'top_k_openai',min_p:'min_p_openai',top_a:'top_a_openai',
        repetition_penalty:'repetition_penalty_openai',seed:'seed',
        presence_penalty:'pres_pen_openai',frequency_penalty:'freq_pen_openai'};
      const parameterKeys=['model','max_completion_tokens','reasoning_effort','stop',...Object.keys(samplerAliases)];
      const abortError=()=>new DOMException('Aborted','AbortError');
      const presetProtocol=Symbol('preset protocol');
      function createGenerationParameters(settings,model,type,messages,options={},kind) {
        const state=settings || chatSettings();
        const protocol=kind ?? state.yj_model_binding?.kind;
        const inactive=config.inactivePresetSamplers?.[protocol];
        if(!Array.isArray(messages))throw new TypeError('Expected chat messages');
        const data={messages:copy(messages),model:model || getChatCompletionModel(state),
          chat_completion_source:state.chat_completion_source || 'openai',stream:!!state.stream_openai && type!=='quiet'};
        if(state.n>1 && !['quiet','impersonate','continue'].includes(type))data.n=state.n;
        for(const [key,alias] of Object.entries(samplerAliases)){
          const value=state[alias] ?? state[key];
          if(typeof value==='number' && Number.isFinite(value) && inactive?.[key]!==value)data[key]=value;
        }
        const effort=state.reasoning_effort;
        if(protocol!=='gemini' && typeof effort==='string' && !['','auto','off','none'].includes(effort.toLowerCase()))
          data.reasoning_effort=effort;
        const stops=getCustomStoppingStrings();
        if(stops.length)data.stop=stops;
        if(options.jsonSchema)data.json_schema=copy(options.jsonSchema);
        for(const key of ['tools','tool_choice','functions','function_call'])
          if(options[key]!==undefined)data[key]=copy(options[key]);
        return {generate_data:data,stream:data.stream,canMultiSwipe:false};
      }
      // Only callers asking for the active preset inherit defaults. Keep explicit
      // protocol aliases authoritative without changing the live page or the caller.
      function withPreset(input={},kind) {
        const {generate_data:data}=createGenerationParameters(chatSettings(),null,'quiet',[],{},kind);
        const defaults=Object.fromEntries(parameterKeys.filter(k=>k!=='model' && data[k]!=null).map(k=>[k,data[k]]));
        if(input.max_completion_tokens!=null || input.max_new_tokens!=null)delete defaults.max_tokens;
        if(input.stopping_strings!=null)delete defaults.stop;
        return {...defaults,...input};
      }
      // StoryHostGenerationRequest admits text, with no remote attachment
      // loader. Building a multipart preview does not authorise sending it.
      const independentInputs={text:value=>typeof value==='string'};
      function isImageInliningSupported() {
        return scriptAPI.main_api==='openai' && !!chatSettings().media_inlining && own(independentInputs,'image_url');
      }
      const requestRoute=Symbol('approved completion binding');
      function completionSender(service,selectBinding=null) {
        return async function sendOpenAIRequest(type,messages,signal,options={}) {
          if(signal?.aborted)throw abortError();
          const state=chatSettings(), binding=selectBinding?.();
          const {generate_data:data}=createGenerationParameters(state,binding?.model || getChatCompletionModel(state),
            type,messages,options,binding?.kind ?? service[presetProtocol]);
          const source=data.chat_completion_source;
          if(binding && options.parameters) {
            if(options.parameters.max_completion_tokens!=null && options.parameters.max_tokens==null)delete data.max_tokens;
            Object.assign(data,options.parameters);
          }
          if(options.responseLength!=null)data.max_tokens=options.responseLength;
          if(typeof options.stream==='boolean')data.stream=options.stream;
          if(types.CHAT_COMPLETION_SETTINGS_READY)await events.emit(types.CHAT_COMPLETION_SETTINGS_READY,data);
          if(binding) {
            if(typeof options.stream==='boolean' && data.stream!==options.stream)throw new Error('Completion mode changed');
            if(data.chat_completion_source!==source || Object.keys(data).some(k=>data[k]!=null && !parameterKeys.includes(k) &&
                !['messages','chat_completion_source','stream','n','tools','json_schema','tool_choice'].includes(k)))
              throw new Error('Unsupported completion setting or provider change');
            data[requestRoute]={binding};
          }
          if(signal?.aborted)throw abortError();
          if((binding || !needsToolEnvelope(data)) && (!Array.isArray(data.messages) ||
             data.messages.some(row=>!row || !independentInputs.text(row.content) ||
             Object.keys(row).some(key=>key!=='role' && key!=='content'))))
            throw new TypeError('Independent requests only accept a role and plain text per message');
          const reply=await service.sendRequest(data,false,signal);
          if(typeof reply!=='function')return reply;
          return async function* readCompletion() {
            const state={reasoning:'',images:[],signature:'',toolSignatures:{}};
            for await(const update of reply()) {
              Object.assign(state,update.state);
              yield {...update,state,toolCalls:update.toolCalls ?? [],logprobs:update.logprobs ?? null};
            }
          };
        };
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
        const route=data[requestRoute];
        if(route?.text) {
          if(route.binding?.kind!=='text' || typeof data.prompt!=='string' || !data.prompt.trim() || data.messages!=null)
            throw new TypeError('Expected an exact text prompt and a text profile');
        } else if(!Array.isArray(data.messages) || !data.messages.length)throw new Error('Expected chat messages');
        const rows=route?.text?undefined:data.messages.map(message=>{
          if(!message || !['user','assistant','system'].includes(message.role) || !independentInputs.text(message.content) ||
              message.tool_calls || message.function_call || route && Object.keys(message).some(key=>!['role','content'].includes(key)))
            throw new TypeError('Expected chat messages with a role and text');
          return {role:message.role,content:message.content};
        });
        const parameters={};
        for(const key of parameterKeys)if(data[key]!=null && data[key]!=='')parameters[key]=copy(data[key]);
        if(data.custom_api?.model) {
          if(parameters.model && parameters.model!==data.custom_api.model)throw new Error('Conflicting requested models');
          parameters.model=data.custom_api.model;
        }
        const payload={type:'generateRaw',parameters,taskID:owner?.commands?owner.id:'',scope:owner?.scope || 'preset'};
        if(route?.binding) {
          if(target || parameters.model!=null && parameters.model!==route.binding.model)
            throw new Error('The request conflicts with the approved profile');
          payload.modelBinding=copy(route.binding);
        }
        if(route?.text)Object.assign(payload,{prompt:data.prompt,textCompletion:true});
        else payload.messages=rows;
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
      function needsToolEnvelope(input) {
        return ['tools','functions'].some(k=>input[k]!=null && (!Array.isArray(input[k]) || input[k].length)) ||
          input.tool_choice!=null || input.function_call!=null;
      }
      // A tool result cannot be projected to the text-only generateRaw
      // contract. Keep the same per-request review and single-flight gate
      // as the panel's POST, without walking a plugin's fetch hooks again.
      function reviewedChat(input,owner,extract,signal) {
        if(extract!==false || owner?.commands || owner?.frameActive || input[requestRoute] ||
           config.manual || !config.session || readOnlyHistory || !panelPresented || typeof independentChat!=='function')
          throw new Error('Tool replies require the active plugin panel and extract=false');
        requestedEndpoint(input);
        if(input.custom_api!=null || input.json_schema!=null || input.response_format!=null ||
           (input.use_sysprompt!==undefined && input.use_sysprompt!==true))
          throw new Error('Unsupported independent tool request settings');
        const epoch=panelEpoch;
        const data={...input};
        delete data.use_sysprompt; // Local createRequestData default.
        const body=JSON.stringify(data);
        const check=()=>{
          if(signal?.aborted || !panelPresented || epoch!==panelEpoch)throw abortError();
        };
        async function once() {
          check();
          const reply=await independentChat(body,signal);
          check();
          if(reply.status<200 || reply.status>=300)throw new Error('HTTP '+reply.status);
          return reply.body;
        }
        if(!data.stream)return once();
        let started=false;
        return async function* readTools() {
          if(started)throw new Error('Stream already read');
          started=true;
          const response=await once();
          check();
          const message=response.choices[0].message;
          const update={text:message.content??'',toolCalls:message.tool_calls??[],swipes:[],state:{}};
          if(message.function_call)update.function_call=message.function_call;
          yield update;
        };
      }
      function chatServiceFor(owner) {
        const active=()=>!owner?.frameActive || owner.frameActive();
        return class ChatCompletionService {
          static TYPE='openai';
          static get [presetProtocol]() {
            return owner?.commands && !config.manual ? owner.modelBinding?.kind : chatSettings().yj_model_binding?.kind;
          }
          static createRequestData(input={}) {
            return Object.fromEntries(Object.entries({stream:false,use_sysprompt:true,...input})
              .filter(([,v])=>v!==undefined));
          }
          static async processRequest(data,options={},extract=true,signal=null) {
            if(options?.presetName && options.presetName!==getLoadedPresetName())throw new Error('Preset not active');
            return this.sendRequest(this.createRequestData(options?.presetName?withPreset(data,this[presetProtocol]):data),extract,signal);
          }
          static async sendRequest(input,extract=true,signal=null) {
            if(signal?.aborted || !active())throw abortError();
            if(needsToolEnvelope(input))return reviewedChat(input,owner,extract,signal);
            const payload=makeGeneration(input,owner);
            if(!input.stream) {
              const lifetime=owner?.frameSignal, linked=lifetime?new AbortController():null;
              const cancel=()=>linked.abort();
              if(lifetime) {
                lifetime.addEventListener('abort',cancel,{once:true});
                signal?.addEventListener('abort',cancel,{once:true});
              }
              try {
                const output=await call(payload,undefined,linked?.signal ?? signal);
                if(signal?.aborted || !active())throw abortError();
                const content=String(output??'');
                return extract ? {content} : {choices:[{message:{role:'assistant',content}}]};
              } finally {
                if(lifetime) {
                  lifetime.removeEventListener('abort',cancel);
                  signal?.removeEventListener('abort',cancel);
                }
              }
            }
            let started=false;
            return async function* readChat() {
              if(started)throw new Error('Stream already read');
              started=true;
              if(signal?.aborted || !active())throw abortError();
              const stop=new AbortController();
              const cancel=()=>stop.abort();
              signal?.addEventListener('abort',cancel,{once:true});
              owner?.frameSignal?.addEventListener('abort',cancel,{once:true});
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
                owner?.frameSignal?.removeEventListener('abort',cancel);
                if(!done)cancel();
              }
            };
          }
        };
      }
      const ChatCompletionService=chatServiceFor(null);
      // These entries describe the names understood by extensions. A provider
      // entry conveys no network access or authority to select a credential.
      const CONNECT_API_MAP=(()=>{
        const map=Object.create(null);
        const add=(name,selected,button,info={})=>{map[name]=Object.freeze({selected,button,...info});};
        for(const source of Object.values(chatSources))add(source,'openai','#api_button_openai',{source});
        for(const type of ['ooba','mancer','vllm','aphrodite','tabby','koboldcpp','togetherai','llamacpp',
          'ollama','infermaticai','dreamgen','openrouter','featherless','huggingface','generic'])
          add(type==='openrouter'?'openrouter-text':type,'textgenerationwebui','#api_button_textgenerationwebui',{type});
        add('kobold','kobold','#api_button');
        map.horde=Object.freeze({selected:'koboldhorde'});
        add('novel','novel','#api_button_novel');
        map.oai=map.openai;
        map.google=map.makersuite;
        map.kcpp=map.koboldcpp;
        return Object.freeze(map);
      })();
      // Public defaults are metadata only. sendText still requires the active
      // native text protocol and rejects server overrides.
      const textCompletionSettings={type:'generic',server_urls:Object.assign(Object.create(null),{
        mancer:'https://neuro.mancer.tech',togetherai:'https://api.together.xyz',infermaticai:'https://api.totalgpt.ai',
        dreamgen:'https://dreamgen.com',openrouter:'https://openrouter.ai/api',featherless:'https://api.featherless.ai/v1'
      })};
      function getTextGenServer(type=null) {
        const address=textCompletionSettings.server_urls?.[type ?? textCompletionSettings.type];
        if(typeof address!=='string' || !address)return '';
        try {
          const url=new URL(address);
          if(['https:','http:'].includes(url.protocol) && !url.username && !url.password && !url.search && !url.hash)
            return address;
        } catch (_) {}
        return '';
      }
      function extractMessageFromData(data,api=null) {
        if(typeof data==='string')return data;
        const choice=data?.choices?.[0];
        let value;
        switch(api ?? scriptAPI.main_api) {
          case 'kobold':value=data?.results?.[0]?.text;break;
          case 'koboldhorde':value=data?.text;break;
          case 'novel':value=data?.output;break;
          case 'textgenerationwebui':
            value=choice?.text ?? choice?.message?.content ?? data?.content ?? data?.response ?? data?.[0]?.content;
            break;
          case 'openai':
            if(Array.isArray(data?.content))
              return data.content.filter(part=>part?.type==='text').map(part=>part.text).join('\n\n');
            value=choice?.message?.content ?? choice?.text ?? data?.text ?? data?.message?.content?.[0]?.text ?? data?.message?.tool_plan;
            break;
        }
        if(Array.isArray(value))return value.filter(part=>!part?.thought && part?.type!=='thinking').map(part=>part?.text || '').join('');
        return typeof value==='string'?value:'';
      }
      function textPrompt(messages,template,overrides,options={}) {
        if(typeof messages==='string')return messages;
        if(!Array.isArray(messages) || messages.some(m=>!m || !['system','assistant','user'].includes(m.role) ||
          typeof m.content!=='string' || Object.keys(m).some(key=>!['role','content','name','ignoreInstruct'].includes(key))))
          throw new TypeError('Expected text messages for the instruct template');
        if(typeof template==='string') {
          if(!template || template!==powerUser.instruct?.preset)throw new Error('Instruct preset unavailable');
          template=powerUser.instruct;
        }
        if(!template && !Object.keys(overrides || {}).length)return messages.map(row=>row.content).join('\n\n');
        const format={...template,...overrides};
        const separator=format.wrap?'\n':'';
        const expand=(value,name)=>format.macro?baseChatReplace(String(value || '').replace(/\{\{name\}\}/gi,()=>name)):value || '';
        return messages.map((row,i)=>{
          if(row.ignoreInstruct)return row.content;
          const user=row.role==='user', system=row.role==='system';
          const last=i===messages.length-1, prefill=last && !options.raw && row.role==='assistant';
          const name=row.name ?? row.role;
          let result='';
          if(!prefill) {
            const key=user || system && format.system_same_as_user?'input':system?'system':'output';
            const prefix=expand(format[key+'_sequence'],name);
            const suffix=expand(format[key+'_suffix'],name) || separator;
            const includeName=!system && (format.names_behavior==='always' || format.names_behavior==='force' && groupId && !user);
            result=(prefix?prefix+separator:'')+(includeName?name+': ':'')+row.content+suffix;
          }
          if(last) {
            const name=options.name || 'assistant';
            const sequence=expand((options.quietToLoud?format.last_output_sequence:format.last_system_sequence) || format.output_sequence,name);
            const bias=prefill?row.content:options.prefill || '';
            const include=options.quietToLoud && (format.names_behavior==='always' || format.names_behavior==='force' && groupId);
            let ending=sequence+(include?separator+name+':':'');
            if(bias)ending+=include?bias:separator+bias.trimStart();
            if(format.wrap)ending=ending.trimEnd();
            if(!include && (!prefill || bias.endsWith('\n')))ending+=separator;
            result+=ending;
          }
          return result;
        }).join('');
      }
      types.GENERATE_AFTER_COMBINE_PROMPTS ??= 'generate_after_combine_prompts';
      types.CONNECTION_PROFILE_CREATED ??= 'connection_profile_created';
      types.CONNECTION_PROFILE_UPDATED ??= 'connection_profile_updated';
      types.CONNECTION_PROFILE_DELETED ??= 'connection_profile_deleted';
      const rawControllers=new Set(),profileMenus=new WeakMap();
      const providedProfiles=ctx.savedModelProfiles ?? settings.connectionManager?.profiles;
      const projectedProfiles=(Array.isArray(providedProfiles)?providedProfiles:[]).filter(Boolean)
        .map(({id,name,model,role})=>({id,name,model,role}));
      function contextModelAPI(service,owner,modelDocument=window.document) {
        function selection(required=true) {
          if(owner?.frameActive && !owner.frameActive())throw abortError();
          const task=!!owner?.commands && !config.manual;
          const binding=task?owner.automaticModelCallsAllowed && owner.modelBinding:chatSettings().yj_model_binding;
          if(!binding || !['text','chat','gemini'].includes(binding.kind) || !binding.model || task && !binding.id) {
            if(!required)return null;
            throw new Error('No approved model binding for this script');
          }
          return copy(binding);
        }
        function parameters(data,accepted) {
          const output={};
          for(const [key,value] of Object.entries(data || {})) {
            if(value==null)continue;
            if(parameterKeys.includes(key))output[key]=copy(value);
            else if(!accepted.includes(key))throw new Error('Unsupported completion setting: '+key);
          }
          return output;
        }
        async function sendText(input,extract,signal,binding) {
          if(signal?.aborted)throw abortError();
          if(binding.kind!=='text' || input.api_type && input.api_type!=='generic' || input.api_server)
            throw new Error('A matching approved text profile without a server override is required');
          const fields=parameters(input,['prompt','stream','api_type','api_server','max_new_tokens','stopping_strings']);
          if(input.max_new_tokens!=null) {
            if(fields.max_tokens!=null && input.max_new_tokens!==fields.max_tokens)throw new Error('Conflicting output lengths');
            fields.max_tokens=input.max_new_tokens;
          }
          if(input.stopping_strings!=null) {
            if(fields.stop!=null && JSON.stringify(fields.stop)!==JSON.stringify(input.stopping_strings))
              throw new Error('Conflicting stop strings');
            fields.stop=copy(input.stopping_strings);
          }
          const reply=await service.sendRequest({model:binding.model,...fields,prompt:input.prompt,stream:!!input.stream,
            [requestRoute]:{binding,text:true}},false,signal);
          if(typeof reply==='function')return reply;
          const content=extractMessageFromData(reply,'textgenerationwebui');
          return extract?{content,reasoning:extractReasoningFromData(reply,{mainApi:'textgenerationwebui'})}:{choices:[{text:content}]};
        }
        class TextCompletionService {
          static TYPE='textgenerationwebui';
          static createRequestData(input={}) {
            const data={stream:false,max_new_tokens:input.max_tokens,...input,api_server:input.api_server ?? getTextGenServer(input.api_type)};
            return Object.fromEntries(Object.entries(data).filter(([,value])=>value!==undefined));
          }
          static constructPrompt(prompt,instructPreset,instructSettings) {
            return textPrompt(prompt,instructPreset,instructSettings);
          }
          static async processRequest(data,options={},extract=true,signal=null) {
            if(options.presetName && options.presetName!==getLoadedPresetName())throw new Error('Preset not active');
            const prepared=this.createRequestData(options.presetName?withPreset(data,'text'):data);
            prepared.prompt=this.constructPrompt(prepared.prompt,options.instructName,options.instructSettings);
            return this.sendRequest(prepared,extract,signal);
          }
          static async sendRequest(input,extract=true,signal=null) {
            return sendText(input,extract,signal,selection());
          }
        }
        function managerAvailable() {
          return settings.connectionManager?.enabled!==false && !settings.disabledExtensions?.includes('connection-manager');
        }
        function activeProfile(binding) {
          if(!managerAvailable())throw new Error('Connection Manager unavailable');
          if(!binding.id)return null;
          const match=projectedProfiles.find(p=>p.id===binding.id && p.model===binding.model && ['chat','summary'].includes(p.role));
          if(!match)return null;
          const source=owner?.commands && !config.manual?'custom':chatSettings().chat_completion_source;
          const api=binding.kind==='text'?'generic':binding.kind==='gemini'?'makersuite':
            CONNECT_API_MAP[source]?.source || 'custom';
          return {...match,api};
        }
        function profileFor(binding,id) {
          const profile=activeProfile(binding);
          if(!profile || profile.id!==id)throw new Error('Profile is not bound to this script');
          return profile;
        }
        class ConnectionManagerRequestService {
          static defaultSendRequestParams={stream:false,signal:null,extractData:true,includePreset:true,includeInstruct:true,instructSettings:{}};
          static getAllowedTypes(){return {openai:'Chat Completion',textgenerationwebui:'Text Completion'};}
          static getSupportedProfiles() {
            if(!managerAvailable())throw new Error('Connection Manager unavailable');
            const binding=selection(false);
            const match=binding && activeProfile(binding);
            return match?[match]:[];
          }
          static getProfile(id){return profileFor(selection(),id);}
          static getProfileIcon(id=settings.connectionManager?.selectedProfile) {
            if(!managerAvailable() || !id)return null;
            const profile=this.getSupportedProfiles().find(row=>row.id===id);
            if(!profile || !modelDocument?.createElement)return null;
            // There is no remote icon directory. Supply a local generic glyph
            // with the actual provider and model as its accessible label.
            const icon=modelDocument.createElement('img');
            icon.className='icon-svg';
            icon.alt=icon.title=profile.api+' - '+profile.model;
            const shape=profile.api==='generic'?'M4 6h16M4 12h16M4 18h10':'M3 4h18v12H9l-6 4Z';
            icon.src='data:image/svg+xml,'+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'+
              '<path d="'+shape+'" fill="none" stroke="currentColor" stroke-width="2"/></svg>');
            return icon;
          }
          static handleDropdown(selector,initial,onChange,onCreate,onUpdate,onDelete) {
            const element=typeof selector==='string'?modelDocument?.querySelector?.(selector):
              selector?.addEventListener?selector:selector?.[0];
            if(!element?.addEventListener || !element.replaceChildren)throw new Error('Profile dropdown unavailable');
            const doc=element.ownerDocument ?? modelDocument;
            profileMenus.get(element)?.();
            let visible;
            const render=(profile,id)=>{
              visible=profile;
              const empty=doc.createElement('option');
              empty.value='';
              empty.textContent='选择连接配置';
              empty.dataset.i18n='Select a Connection Profile';
              element.replaceChildren(empty);
              if(profile) {
                const group=doc.createElement('optgroup'), option=doc.createElement('option');
                group.label=this.getAllowedTypes()[CONNECT_API_MAP[profile.api].selected];
                option.value=profile.id;
                option.textContent=profile.name;
                group.appendChild(option);
                element.appendChild(group);
              }
              element.value=profile && id===profile.id?id:'';
            };
            render(this.getSupportedProfiles()[0],initial);
            const change=()=>onChange?.(visible && element.value===visible.id && this.isProfileSupported(visible)?{...visible}:undefined);
            element.addEventListener('change',change);
            // A notification may refresh an option, but can never add a
            // profile outside the current native binding.
            const refresh=async (before,after,notify)=>{
              if(!managerAvailable() || owner?.frameSignal?.aborted)return;
              const next=after && this.isProfileSupported(after)?this.getProfile(after.id):null;
              if(!next && (!visible || before?.id!==visible.id))return;
              const selected=!!visible && element.value===visible.id;
              if(next && typeof after.name==='string')next.name=after.name;
              render(next,selected?next?.id:'');
              if(selected)await change();
              await notify?.();
            };
            const listeners=[
              [types.CONNECTION_PROFILE_CREATED,value=>refresh(null,value,()=>onCreate?.(value))],
              [types.CONNECTION_PROFILE_UPDATED,(prev,value)=>refresh(prev,value,()=>onUpdate?.(prev,value))],
              [types.CONNECTION_PROFILE_DELETED,value=>refresh(value,null,()=>onDelete?.(value))]
            ];
            const detach=()=>{
              element.removeEventListener('change',change);
              for(const [key,listener] of listeners)(events.off || events.removeListener)?.call(events,key,listener);
              owner?.frameSignal?.removeEventListener('abort',detach);
              profileMenus.delete(element);
            };
            profileMenus.set(element,detach);
            for(const [key,listener] of listeners)events.on(key,listener);
            owner?.frameSignal?.addEventListener('abort',detach,{once:true});
            return detach;
          }
          static isProfileSupported(profile) {
            if(!profile?.id || !managerAvailable())return false;
            const active=this.getSupportedProfiles()[0];
            return !!active && active.id===profile.id && active.model===profile.model && (!profile.api || profile.api===active.api);
          }
          static validateProfile(profile) {
            if(!this.isProfileSupported(profile))throw new Error('Profile is not bound to this script');
            return CONNECT_API_MAP[this.getProfile(profile.id).api];
          }
          static constructPrompt(prompt,id,overrides=null) {
            const entry=CONNECT_API_MAP[this.getProfile(id).api];
            return entry.selected==='openai'?prompt:textPrompt(prompt,null,overrides);
          }
          static async sendRequest(id,prompt,maxTokens,custom={},overrides={}) {
            const options={...this.defaultSendRequestParams,...custom};
            if(Object.keys(options).some(key=>!['stream','signal','extractData','includePreset','includeInstruct','instructSettings'].includes(key)))
              throw new Error('Unsupported connection profile option');
            if(options.signal?.aborted)throw abortError();
            const binding=selection();
            const profile=profileFor(binding,id);
            const extra=parameters(overrides,[]);
            if(extra.model!=null && extra.model!==profile.model)throw new Error('Cannot override the bound model');
            const fields={model:profile.model,stream:!!options.stream,
              ...(maxTokens==null || extra.max_completion_tokens!=null?{}:{max_tokens:maxTokens}),...extra};
            const values=options.includePreset?withPreset(fields,binding.kind):fields;
            if(binding.kind==='text') {
              const text=textPrompt(prompt,null,options.includeInstruct?options.instructSettings:null);
              return sendText({...values,prompt:text},options.extractData,options.signal,binding);
            }
            const messages=typeof prompt==='string'?[{role:'user',content:prompt}]:prompt;
            const reply=await service.sendRequest({...values,messages,[requestRoute]:{binding}},false,options.signal);
            if(!options.extractData || typeof reply==='function')return reply;
            return {content:extractMessageFromData(reply,'openai'),
              reasoning:extractReasoningFromData(reply,{mainApi:'openai',ignoreShowThoughts:true})};
          }
        }
        async function dispatch(stream,type,data={},options={}) {
          const api=options.api ?? data.api ?? scriptAPI.main_api;
          const signal=options.signal ?? data.signal ?? (stream?streamingProcessor?.abortController?.signal:null) ??
            externalController?.signal ?? scriptGeneration?.controller.signal;
          if(signal?.aborted)throw abortError();
          const binding=selection();
          const settings=parameters(options,['api','signal','responseLength','tools','jsonSchema','tool_choice']);
          if(api==='textgenerationwebui') {
            if(options.tools?.length || options.jsonSchema || options.tool_choice)
              throw new Error('Text requests do not support tools or schemas');
            const {api:requested,signal:source,...input}=data;
            if(options.responseLength!=null)settings.max_tokens=options.responseLength;
            return sendText({...input,...settings,stream},false,signal,binding);
          }
          if(api!=='openai')throw new Error('Generation API unavailable');
          const fields=parameters(data,['prompt','signal','stream','api']);
          return completionSender(service,()=>binding)(type,data.prompt,signal,
            {...options,stream,parameters:{...fields,...settings}});
        }
        async function generateRawData(options={}) {
          const {prompt='',systemPrompt='',prefill='',responseLength,signal,api=scriptAPI.main_api,
            instructOverride,quietToLoud,jsonSchema}=options;
          if(signal?.aborted)throw abortError();
          const binding=selection();
          const controls=parameters(options,['prompt','systemPrompt','api','instructOverride','quietToLoud','responseLength',
            'prefill','signal','jsonSchema']);
          if(responseLength>0)controls.max_tokens=responseLength;
          if(api!=null && !['openai','textgenerationwebui'].includes(api))throw new Error('Generation API unavailable');
          const text=api==='textgenerationwebui';
          if(text && (binding.kind!=='text' || jsonSchema))throw new Error('Expected a text profile and a plain text prompt');
          const substitute=value=>{
            if(typeof value!=='string')throw new TypeError('Expected plain text');
            return baseChatReplace(value);
          };
          const rows=typeof prompt==='string'?[{role:'user',content:prompt.trim()}]:prompt;
          if(!Array.isArray(rows) || !rows.length && !systemPrompt)throw new TypeError('Expected chat messages');
          const messages=rows.map(row=>{
            if(!row || !['user','assistant','system'].includes(row.role) ||
               Object.keys(row).some(key=>!['role','content'].includes(key) && !(text && key==='name')))
              throw new TypeError('Expected a role and plain text per message');
            return {...row,content:substitute(row.content)};
          });
          const system=substitute(systemPrompt ?? '').trim(), bias=substitute(prefill ?? '');
          const controller=new AbortController(), cancel=()=>controller.abort();
          rawControllers.add(controller);
          signal?.addEventListener('abort',cancel,{once:true});
          const stopped=types.GENERATION_STOPPED;
          if(stopped)events.on(stopped,cancel);
          try {
            if(text) {
              const who=role=>role==='user'?currentUserName():role==='assistant'?currentCharacterName():'';
              const instruct=!instructOverride && powerUser.instruct?.enabled?powerUser.instruct:null;
              let value;
              if(instruct) {
                const story=system?substitute(instruct.story_string_prefix || '')+system+
                  substitute(instruct.story_string_suffix || (instruct.wrap?'\n':'')):'';
                const turns=messages.map(row=>({...row,name:row.name ?? who(row.role)}));
                value=story+textPrompt(turns,instruct,null,{name:currentCharacterName(),prefill:bias,quietToLoud,raw:true});
              } else {
                const lines=messages.map(row=>{
                  const name=row.name ?? who(row.role);
                  return (name?name+': ':'')+row.content;
                });
                if(system)lines.unshift(system);
                value=lines.join('\n')+'\n'+bias;
              }
              const combined={prompt:value,dryRun:false};
              if(types.GENERATE_AFTER_COMBINE_PROMPTS)await events.emit(types.GENERATE_AFTER_COMBINE_PROMPTS,combined);
              return await sendText(withPreset({...controls,prompt:combined.prompt},binding.kind),false,controller.signal,binding);
            }
            if(system)messages.unshift({role:'system',content:system});
            if(bias)messages.push({role:'assistant',content:bias});
            const prepared={chat:messages,dryRun:false};
            if(types.CHAT_COMPLETION_PROMPT_READY)await events.emit(types.CHAT_COMPLETION_PROMPT_READY,prepared);
            return await completionSender(service,()=>binding)('quiet',prepared.chat,controller.signal,
              {jsonSchema,stream:false,parameters:controls});
          } finally {
            rawControllers.delete(controller);
            signal?.removeEventListener('abort',cancel);
            if(stopped)(events.off || events.removeListener)?.call(events,stopped,cancel);
          }
        }
        return {TextCompletionService,ConnectionManagerRequestService,generateRawData,
          sendGenerationRequest:(type,data,options)=>dispatch(false,type,data,options),
          sendStreamingRequest:(type,data,options)=>dispatch(true,type,data,options)};
      }
      Object.assign(contextExtras,{CONNECT_API_MAP,getTextGenServer,textCompletionSettings,extractMessageFromData},
        contextModelAPI(ChatCompletionService,null));
      Object.defineProperties(contextExtras,{
        maxContext:{enumerable:true,get:()=>chatSettings().openai_max_context ?? ctx.maxContext},
        chatCompletionSettings:{enumerable:true,get:chatSettings}
      });
      helper.generateRaw=window.generateRaw=scriptGenerate;
      const baseContext = () => {
        const live=getContext();
        return {...contextExtras,...live,...toolAPI,...slashAPI,...macroAPI,...templateAPI,...sharedAPI,...scriptAPI,
          get streamingProcessor(){return streamingProcessor;},get onlineStatus(){return hostOnlineStatus();},
          ChatCompletionService,mainApi:scriptAPI.main_api,extensionTypes,characters,worldInfo,modules:extrasModules,
          getApiUrl,doExtrasFetch,
          variables,characterId:selectedID,name2:currentCharacterName(),name1:currentUserName(),userAvatar:currentUserAvatar(),groupId,groups,
          promptManager:live.promptManager || window.promptManager || promptFacade,
          eventTypes:types,event_types:types,extensionPrompts,setExtensionPrompt,getChatMessages,
          setChatMessages:helper.setChatMessages,setChatMessage:helper.setChatMessage,
          chatId:config.session,chatName:config.chatAlias || config.session,currentChatId:config.session,
          getCurrentChatId:()=>config.session,chatMetadata:metadata,powerUserSettings:powerUser,extensionSettings:settings,
          saveSettings:window.SillyTavern.saveSettings,saveSettingsDebounced:window.SillyTavern.saveSettingsDebounced,
          callGenericPopup:contextExtras.callGenericPopup ?? helper.callGenericPopup,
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
        saveMetadataDebounced,saveSettingsDebounced:window.SillyTavern.saveSettingsDebounced,
          registerExtensionSettings:settingsPanel.register};
      window.__stSlashModule=slashAPI;
      window.__stToolsModule=toolAPI;
      window.__stPopupModule={callGenericPopup:helper.callGenericPopup,POPUP_TYPE:popupTypes,POPUP_RESULT:popupResults};
      window.__stPowerUserModule={power_user:baseContext().powerUserSettings,
        addEphemeralStoppingString,flushEphemeralStoppingStrings,getCustomStoppingStrings};
      window.__stUtilsModule={delay:ms=>new Promise(resolve=>setTimeout(resolve,ms)),
        debounce:(fn,ms=0)=>{let timer;return function(...args){clearTimeout(timer);timer=setTimeout(()=>fn.apply(this,args),ms);};},
        uuidv4:freshUUID,escapeRegex:s=>String(s).replace(/[.*+?^$()|[\]\\]/g,'\\$&')};
      Object.assign(window.__stWorldInfoModule ||= {},{world_info:worldInfo,world_names:catalog.names,
        selected_world_info:catalog.global,loadWorldInfo,saveWorldInfo,updateWorldInfoList,getWorldInfoSettings,
        createNewWorldInfo,deleteWorldInfo,deleteWorldInfoEntry,convertCharacterBook,checkWorldInfo,getWorldInfoPrompt,
        setWorldInfoButtonClass,
        reloadEditor,charUpdatePrimaryWorld,onWorldInfoChange,
        METADATA_KEY,worldInfoCache,newWorldInfoEntryTemplate,createWorldInfoEntry,getFreeWorldEntryUid,
        originalWIDataKeyMap,setWIOriginalDataValue,deleteWIOriginalDataValue,duplicateWorldInfoEntry,
        sortWorldInfoEntries,splitKeywordsAndRegexes,getFreeWorldName,getSortedEntries});
      if (window.__stOpenAIModule) {
        const openai_settings=[],openai_setting_names=Object.create(null);
        function refreshActivePreset(){
          presetEpoch++;
          queuedPresetSync=null;
          // Older projections may omit this optional string. Keep the
          // read default out of saved presets, and let a later real value
          // participate normally in refreshModelSettings' key replacement.
          const live=window.__stOpenAIModule.oai_settings;
          publishPresetRegex(live);
          rememberPreset(live);
          if(live && !own(live,'send_if_empty') && Object.isExtensible(live))
            Object.defineProperty(live,'send_if_empty',{configurable:true,get(){return '';},set(value){
              Object.defineProperty(this,'send_if_empty',{configurable:true,enumerable:true,writable:true,value});
            }});
          updatePresetIndex();
        }
        updatePresetIndex=()=>{
          const name=getLoadedPresetName();
          for(const key of Object.keys(openai_setting_names))delete openai_setting_names[key];
          openai_settings.length=0;
          // Other presets' private prompts never enter this page implicitly.
          if(name) {
            openai_setting_names[name]=0;
            openai_settings.push(copy(chatSettings()));
          }
        };
        Object.assign(window.__stOpenAIModule,{getChatCompletionModel,chat_completion_sources:chatSources,
          openai_max_stop_strings:4,
          openai_setting_names,openai_settings,refreshActivePreset,createGenerationParameters,
          parseExampleIntoIndividual,prepareOpenAIMessages,ChatCompletion,Message,MessageCollection,
          setOpenAIMessages,setOpenAIMessageExamples,setupChatCompletionPromptManager,
          getStreamingReply,tryParseStreamingError,isImageInliningSupported,
          proxies:Object.freeze([Object.freeze({name:'None',url:'',password:''})]),
          sendOpenAIRequest:completionSender(ChatCompletionService)});
        refreshActivePreset();
        window.__stOpenAIModule.promptManager ??= window.promptManager || getContext().promptManager || promptFacade;
      }
      window.__stContextModule={getContext:baseContext,default:baseContext};
      Object.assign(window.__stExtensionsModule,{extensionTypes,UNSET_VALUE,...cardFieldAPI});
      window.__stVariablesModule=variableModule;
      window.__stUserModule={getCurrentUserHandle};
      window.__stGroupModule={selected_group:groupId,groups,get is_group_generating(){return groupGeneration!==null;},saveGroupChat,editGroup,generateGroupWrapper};
      window.__stTimeModule={getMessageTimeStamp:messageTime};
      // Characters in this document are the visible cast of one branch.
      // A name, array index or DOM attribute is never a native authority.
      {
        types.CHARACTER_DELETED ??= 'characterDeleted';
        types.CHARACTER_EDITED ??= 'character_edited';
        types.CHAT_CHANGED ??= 'chat_id_changed';
        types.CHAT_LOADED ??= 'chatLoaded';
        types.CHAT_RENAMED ??= 'chat_renamed';
        types.MESSAGE_SWIPED ??= 'message_swiped';
        if(cardOwner && config.chatAlias && !groupId)cardOwner.chat=config.chatAlias;
        const fields=['name','description','personality','scenario','first_mes','mes_example','alternate_greetings','tags'];
        const originalCard=Object.fromEntries(fields.map(key=>[key,copy(cardOwner?.[key])]));
        let changing=false, scheduled=null, reading=null, characterEpoch;
        const memberAt=id=>/^(0|[1-9]\d*)$/.test(String(id))?rosterMember(Number(id)):undefined;
        const busy=()=>!!(personaGrant?.busy || groupGeneration || scriptGeneration || currentGeneration || pendingRow || sendPressed ||
          transcriptSaving || queuedChatSave || metadataWrite || queuedMetadata || pendingMessages.size || pendingFields.size);
        function ownerPage(editing=false) {
          return panelPresented && !!characterEpoch && !characterPageRetired && !config.manual && !readOnlyHistory && !!config.session &&
            selectedID===chid && !!speakerBookAvatar && roster[chid]?.avatar===speakerBookAvatar &&
            characters[chid]===cardOwner && cardOwner?.avatar===speakerBookAvatar &&
            (editing || hasBoundCharacterSelection());
        }
        function requireOwner(editing=false) {
          if(!ownerPage(editing) || busy() || changing || reading)
            throw new Error('Use the current idle character panel for this operation');
        }
        function notice(error) {
          window.toastr?.warning?.(error?.message || '角色操作未完成');
          report('cardFields','host');
        }
        function cancelSave() {
          const ticket=scheduled;
          if(!ticket)return false;
          scheduled=null;
          clearTimeout(ticket.timer);
          ticket.resolve(false);
          return true;
        }
        receiveCharacterEpoch=epoch=>{
          if(epoch===characterEpoch || characterPageRetired)return;
          characterRevision++;
          characterEpoch=epoch;
          cancelSave();
        };
        onPanelDismiss.add(()=>receiveCharacterEpoch(null));
        async function change(operation,data) {
          requireOwner(operation==='edit');
          cancelSave();
          changing=true;
          const generation=++characterRevision;
          try {
            const receipt=await call({type:'changeProjectedCharacter',session:config.session,epoch:characterEpoch,
              operation,avatar:speakerBookAvatar,...data});
            if(receipt?.saved!==true || receipt.operation!==operation || receipt.session!==config.session)
              throw new Error('The current character change was not confirmed');
            // The previous document must not receive the next speaker's data.
            const current=generation===characterRevision && ownerPage(operation==='edit');
            if(operation==='rename') {
              if(!current || receipt.name!==data.name)throw new Error('Chat name changed during review');
              return true;
            }
            characterPageRetired=true;
            receiveSharedPersonas(null);
            if(!current)throw new Error('Character page changed during review');
            return true;
          } finally {changing=false;}
        }
        async function deleteCharacter(key,{deleteChats=true}={}) {
          // Native history is a shared timeline. A card cannot grant deletion
          // of it or of all other games that use the same archived character.
          if(deleteChats!==false)throw new Error('请保留聊天记录并使用 deleteChats: false 仅移除本分支角色');
          const keys=[...new Set(Array.isArray(key)?key:[key])];
          if(!keys.length)return false;
          const rows=keys.map(avatar=>{
            const index=roster.findIndex(item=>item.avatar===avatar), member=rosterMember(index);
            if(!member || !avatar)throw new Error('Only visible members can be removed');
            return {id:index,character:member.row};
          });
          await change('remove',{targets:keys});
          for(const item of rows)await events.emit(types.CHARACTER_DELETED,item);
          return true;
        }
        async function setUserName(value,{toastPersonaNameChange=true}={}) {
          if(typeof value!=='string' || !value.trim())throw new Error('A player name is required');
          const name=value.trim();
          if(name===currentUserName())return;
          await change('user',{name});
          confirmedUserName=name;
          refreshHostBindings('name1');
          const label=window.document?.getElementById?.('your_name');
          if(label)label.textContent=name;
          if(toastPersonaNameChange && powerUser.persona_show_notifications)window.toastr?.success?.('本局玩家名已更新');
        }
        function changedFields() {
          const changes={};
          for(const key of fields) {
            const original=originalCard[key], candidates=[cardOwner[key],cardOwner.data?.[key]];
            if(key==='name' && bookForm?.name)candidates.push(bookForm.name.value);
            for(const next of candidates) {
              if(sameJSON(original,next))continue;
              const list=key==='alternate_greetings' || key==='tags';
              if(list ? !Array.isArray(next) || next.some(item=>typeof item!=='string') : typeof next!=='string')
                throw new Error('Invalid character field '+key);
              if(own(changes,key) && !sameJSON(changes[key],next))throw new Error('Conflicting character edits for '+key);
              changes[key]=copy(next);
            }
          }
          return changes;
        }
        async function flushTicket(ticket) {
          if(!ticket || scheduled!==ticket)return false;
          scheduled=null;
          clearTimeout(ticket.timer);
          try {
            requireOwner(true);
            if(ticket.selection!==characterRevision || ticket.chat!==transcriptEpoch ||
               !sameJSON(ticket.changes,changedFields()) || ticket.world!==(bookForm?.world?.value ?? ''))
              throw new Error('The projected character changed before saving');
            const changed=Object.keys(ticket.changes).length!==0;
            const primary=bookForm && (catalog.character[0] || '')!==ticket.world;
            if(primary && changed)throw new Error('Save the world book separately from the character');
            if(primary) {
              await charUpdatePrimaryWorld(ticket.world);
              if(ticket.selection!==characterRevision || ticket.chat!==transcriptEpoch)
                throw new Error('The active panel changed during world book review');
            }
            else if(changed) {
              await change('edit',{changes:ticket.changes});
              await events.emit(types.CHARACTER_EDITED,{detail:{id:chid,character:cardOwner}});
            }
            ticket.resolve(!!(primary || changed));
          } catch (error) {ticket.reject(error);}
          return ticket.done;
        }
        function saveCharacterDebounced() {
          let changes;
          try {requireOwner(true);changes=changedFields();}
          catch(error) {cancelSave();notice(error);return Promise.resolve(false);}
          if(scheduled && (scheduled.selection!==characterRevision || scheduled.chat!==transcriptEpoch))cancelSave();
          const ticket=scheduled || {selection:characterRevision,chat:transcriptEpoch};
          if(!scheduled) {
            scheduled=ticket;
            ticket.done=new Promise((resolve,reject)=>Object.assign(ticket,{resolve,reject}));
            ticket.done.catch(notice);
          }
          ticket.changes=changes;
          ticket.world=bookForm?.world?.value ?? '';
          clearTimeout(ticket.timer);
          const arm=Symbol();
          ticket.arm=arm;
          ticket.timer=setTimeout(()=>{
            if(ticket.arm===arm)flushTicket(ticket).catch(()=>{});
          },1000);
          return ticket.done;
        }
        saveCharacterDebounced.cancel=cancelSave;
        saveCharacterDebounced.flush=()=>flushTicket(scheduled);
        async function readCurrent() {
          if(!hasBoundCharacterSelection() || readOnlyHistory || config.manual || !config.session ||
             !checkpoint.revision || busy() || changing)throw new Error('No idle projected chat is available');
          const revision=checkpoint.revision, chat=transcriptEpoch, selection=characterRevision;
          if(!reading) {
            const request=call({type:'readPluginTranscript',session:config.session,revision});
            reading={request,revision,chat,selection};
          }
          const ticket=reading;
          try {
            const result=await ticket.request;
            const header=decodeMetadata(result?.metadata);
            if(ticket.revision!==revision || ticket.chat!==chat || ticket.selection!==selection ||
               !hasBoundCharacterSelection() || characterRevision!==selection || busy() || changing ||
               revision!==checkpoint.revision || chat!==transcriptEpoch || header?.revision!==revision ||
               result?.saved!==false || typeof result.chatJSON!=='string')throw new Error('The shared chat changed');
            const rows=JSON.parse(result.chatJSON);
            if(!Array.isArray(rows) || rows.some(row=>!dictionary(row)))throw new Error('Invalid native chat receipt');
            return {rows,header,variables:result.variables,chat,selection,revision};
          } finally {if(reading===ticket)reading=null;}
        }
        async function getPastCharacterChats(id=null) {
          // Group chats are not private conversations with each member.
          const entry=memberAt(id ?? selectedID);
          if(!entry || entry.row!==cardOwner || groupId || !config.session || !hasBoundCharacterSelection())return [];
          // Hidden automatic tasks may read the snapshot already lent to this
          // page. Never open a second branch or include pending player input.
          const rows=panelPresented && !config.manual && !readOnlyHistory && !busy() && !changing && checkpoint.revision?
            (await readCurrent()).rows:
            transcriptBase.filter(line=>!line.system && !line.hidden && !pendingUser(line.row))
              .map(line=>({name:line.name,is_user:line.user,mes:line.text,send_date:line.date}));
          const last=rows[rows.length-1];
          const bytes=new TextEncoder().encode(rows.map(row=>JSON.stringify(row)).join('\n')).length;
          return [{file_name:currentName()+'.jsonl',file_size:(bytes/1024).toFixed(2)+'kb',
            chat_items:rows.length,mes:last?.mes ?? last?.message ?? '',last_mes:last?.send_date ?? ''}];
        }
        function assertCleanChat() {
          const rows=getContext().chat;
          if(transcriptEdit(rows) || transcriptVariables().length || !sameJSON(readMetadata(),checkpoint.data) ||
             rows.some(row=>!readOnlyMessage(row) && !sameJSON(messageData(row),messageBases.get(row) || {})))
            throw new Error('Save local chat edits before reloading');
        }
        let reloading, notifyingChat=false;
        function reloadCurrentChat() {
          if(notifyingChat)return Promise.resolve(false);
          if(reloading)return reloading;
          const operation=(async()=>{
            assertCleanChat();
            const snapshot=await readCurrent();
            if(snapshot.selection!==characterRevision || snapshot.chat!==transcriptEpoch ||
               snapshot.revision!==checkpoint.revision || busy() || changing || !hasBoundCharacterSelection())
              throw new Error('Cannot replace a different chat');
            assertCleanChat();
            if(dictionary(snapshot.variables) && typeof config.acceptChatVariables==='function') {
              config.acceptChatVariables(storedVariables(snapshot.variables,'chat'));
              refreshVariables('chat');
            }
            checkpoint=snapshot.header;
            showMetadata(checkpoint.data);
            window.__yjReplaceChat(snapshot.rows);
            paintNotices();
            swipe.refresh();
            const detail={id:chid,character:cardOwner};
            notifyingChat=true;
            try {
              await events.emit(types.CHAT_LOADED,{detail});
              await events.emit(types.CHAT_CHANGED,config.session);
            } finally {notifyingChat=false;}
          })();
          reloading=operation;
          const finish=()=>{if(reloading===operation)reloading=null;};
          operation.then(finish,finish);
          return operation;
        }
        function element(tag,className,text) {
          const node=document.createElement(tag);
          if(className)node.className=className;
          if(text!=null)node.textContent=text;
          if(tag==='button')node.type='button';
          return node;
        }
        let swipePreview;
        discardSwipePreview=()=>{
          swipePreview?.remove();
          swipePreview=undefined;
        };
        function showSwipeButtons() {
          swipeHidden=countersHidden=false;
          discardSwipePreview();
          const rows=getContext().chat, row=rows?.[rows.length-1];
          const last=window.document?.getElementById?.('chat')?.querySelector?.('.last_mes');
          if(!last || !row)return;
          const index=last.getAttribute('mesid');
          if(index!=null && String(rows.length-1)!==index)return;
          const choices=Array.isArray(row.swipes)?row.swipes:[];
          const local=!row.is_system && !row.is_user && !readOnlyMessage(row) &&
            !readOnlyHistory && choices.length>0 && Number.isInteger(row.swipe_id) &&
            choices.every(item=>typeof item==='string') && row.swipe_id>=0 && row.swipe_id<choices.length;
          const native=swipeAllowed(), supported=local || native;
          const positionLabel=index=>local?(index+1)+'\u200b/\u200b'+choices.length:'第 '+(index+1)+' 项';
          let preview=last.querySelector('[data-yj-swipe]');
          preview?.remove();
          for(const node of last.querySelectorAll?.('.swipe_left,.swipe_right,.swipes-counter') || []) {
            node.hidden=!supported;
            if(supported) {
              node.style.display='';
              if(node.classList.contains('swipes-counter'))node.textContent=positionLabel(row.swipe_id);
            }
          }
          if(!supported || last.querySelector('.swipes-counter'))return;
          // Alternative texts stay in the native review unless the extension
          // already supplied local previews. Nothing here triggers generation.
          preview=swipePreview=element('div');
          preview.setAttribute('data-yj-swipe','preview');
          let position=row.swipe_id;
          const previous=element('button','swipe_left','‹'), next=element('button','swipe_right','›');
          const count=element('span','swipes-counter'), text=element('div','yj-swipe-preview');
          const choose=element('button','','申请切换');
          previous.setAttribute('aria-label','上一个候选');
          next.setAttribute('aria-label','下一个候选');
          function paint() {
            previous.disabled=position===0;
            next.disabled=local && position===choices.length-1;
            previous.hidden=next.hidden=local && choices.length<2;
            count.textContent=positionLabel(position);
            text.textContent=!local || position===row.swipe_id?'':'候选预览  '+choices[position];
            choose.hidden=!native || !local || position===row.swipe_id;
          }
          previous.addEventListener('click',()=>{
            if(!local)swipe.left(null,{message:row}).catch(notice);
            else if(position>0){position--;paint();}
          });
          next.addEventListener('click',()=>{
            if(!local)swipe.right(null,{message:row}).catch(notice);
            else if(position+1<choices.length){position++;paint();}
          });
          choose.addEventListener('click',()=>swipe.to(null,position>row.swipe_id?'right':'left',
            {message:row,forceSwipeId:position}).catch(notice));
          for(const node of [previous,count,next,text,choose])preview.appendChild(node);
          (last.querySelector('.mes_buttons') || last).appendChild(preview);
          paint();
        }
        function panel() {
          if(!window.document?.body || !document.createElement)throw new Error('Character controls need the extension panel');
          let root=document.getElementById('right-nav-panel');
          if(!root) {
            root=element('details');
            root.id='right-nav-panel';
            root.style.cssText='margin:12px 0;padding:12px;border:1px solid #8886;border-radius:14px';
            root.appendChild(element('summary','',config.chatAlias?'在场角色 · '+config.chatAlias:'在场角色')).id='yj-character-title';
            root.open=true;
            document.body.appendChild(root);
          }
          return root;
        }
        const favKey=avatar=>'cast.favourite.'+config.session+'.'+avatar;
        const isFavourite=entry=>{
          const value=entry.row.fav ?? entry.row.data?.extensions?.fav ?? accountStorage.getItem(favKey(entry.avatar));
          return value===true || value==='true';
        };
        function characterButton(entry,id,small) {
          const item=element('button',small?'avatar':'character_select');
          item.style.cssText='display:inline-flex;align-items:center;gap:8px;padding:4px;min-width:44px;'+
            'min-height:44px;text-align:left;color:inherit;background:transparent;border:0;overflow-wrap:anywhere';
          item.setAttribute('chid',String(id));
          item.setAttribute('aria-label',entry.name);
          item.setAttribute('aria-pressed',String(String(selectedID)===String(id)));
          item.title=entry.name;
          const image=element('img');
          image.width=36; image.height=36; image.alt='';
          image.style.cssText='border-radius:10px;object-fit:cover';
          image.src=getThumbnailUrl('avatar',entry.avatar);
          item.appendChild(image);
          if(!small)item.appendChild(element('span','ch_name',entry.name));
          item.addEventListener('click',()=>selectCharacterById(id).catch(notice));
          return item;
        }
        async function favsToHotswap() {
          const root=panel();
          let hot=root.querySelector('.hotswap');
          if(!hot)hot=root.appendChild(element('div','hotswap'));
          const buttons=[];
          roster.forEach((_,id)=>{
            const entry=rosterMember(id);
            if(entry && isFavourite(entry))buttons.push(characterButton(entry,id,true));
          });
          if(!buttons.length)buttons.push(element('small','',hot.getAttribute('no_favs') || '尚未收藏在场角色'));
          hot.replaceChildren(...buttons);
        }
        async function printCharacters(fullRefresh=false) {
          const root=panel();
          let list=document.getElementById('rm_print_characters_block');
          if(!list) {
            list=element('div');
            list.id='rm_print_characters_block';
            root.appendChild(list);
          }
          const offset=fullRefresh?0:list.scrollTop;
          const nodes=[];
          roster.forEach((_,id)=>{
            const entry=rosterMember(id);
            if(!entry)return;
            const line=element('div','yj-character');
            line.style.cssText='display:flex;align-items:center;justify-content:space-between;gap:8px';
            line.appendChild(characterButton(entry,id,false));
            const fav=element('button','fav_button',isFavourite(entry)?'★':'☆');
            fav.style.cssText='min-width:44px;min-height:44px;border:0;background:transparent;color:inherit;font-size:22px';
            fav.setAttribute('aria-label','收藏 '+entry.name);
            fav.setAttribute('aria-pressed',String(isFavourite(entry)));
            fav.disabled=!!(readOnlyHistory || config.manual || !config.session || !entry.avatar);
            fav.addEventListener('click',()=>{
              if(fav.disabled || characterPageRetired || rosterMember(id)!==entry)return;
              const value=!isFavourite(entry);
              accountStorage.setItem(favKey(entry.avatar),String(value));
              entry.row.fav=value;
              printCharacters().catch(notice);
            });
            line.appendChild(fav);
            nodes.push(line);
          });
          list.replaceChildren(...nodes);
          list.scrollTop=offset;
          await favsToHotswap();
        }
        async function selectCharacterById(id,{switchMenu=true}={}) {
          const member=memberAt(id);
          if(!member)throw new RangeError('The selected character is outside the visible cast');
          if(busy() || changing || reading || scheduled || characterPageRetired)
            throw new Error('Finish the current operation before switching characters');
          if(member.row!==cardOwner) {
            await change('select',{target:member.avatar});
            setCharacterId(id);
            return;
          }
          resetCharacterSelection();
          if(speakerBookAvatar)syncSpeakerBookForm();
          if(switchMenu) {
            await printCharacters();
            panel().open=true;
            document.getElementById('rm_print_characters_block')?.querySelector?.('[aria-pressed="true"]')?.focus?.();
          }
        }
        const currentName=()=>config.chatAlias || config.session;
        const fileMatches=name=>typeof name==='string' && [config.session,currentName()].some(
          item=>item && (name===item || name===item+'.jsonl'));
        async function renameChat(oldFileName,newName) {
          if(!fileMatches(oldFileName))throw new Error('Open the current chat before renaming it');
          if(typeof newName!=='string')throw new Error('Enter a chat name');
          const name=newName.trim().replace(/\.jsonl$/i,'').trim();
          if(!name || /[\\/\u0000-\u001F]/.test(name) || name==='.' || name==='..')
            throw new Error('Invalid chat name');
          requireOwner();
          if(name===currentName())return name;
          const previous=currentName();
          await change('rename',{previous,name});
          config.chatAlias=name;
          if(!groupId)cardOwner.chat=name;
          const title=window.document?.getElementById?.('yj-character-title');
          if(title)title.textContent='在场角色 · '+name;
          await events.emit(types.CHAT_RENAMED,{avatarId:groupId?undefined:speakerBookAvatar,groupId,
            oldFileName:previous+'.jsonl',newFileName:name+'.jsonl'});
          return name;
        }
        function updateChatMetadata(values,reset=false) {
          if(!dictionary(values) || readOnlyHistory || characterPageRetired || !hasBoundCharacterSelection() ||
             config.manual || !config.session)throw new Error('Chat metadata is not editable');
          const patch=copy(customMetadata(values));
          if(!sameJSON(customMetadata(values),patch))throw new Error('Expected JSON metadata');
          // The caller explicitly saves after changing the live object. The
          // native owner retains variables, book bindings and integrity data.
          showMetadata(reset?patch:{...readMetadata(),...patch});
        }
        async function openCharacterChat(name) {
          if(groupId || !fileMatches(name) || !hasBoundCharacterSelection())
            throw new Error('Only the active character chat is shared');
          return reloadCurrentChat();
        }
        async function openGroupChat(group,chat) {
          requireGroup(group);
          if(!fileMatches(chat))throw new Error('Only the current group branch is shared');
          return reloadCurrentChat();
        }
        function editableChat() {
          if(busy() || changing || reading || characterPageRetired || !hasBoundCharacterSelection() ||
             config.manual || readOnlyHistory || !config.session || !checkpoint.revision)
            throw new Error('Use the current idle chat panel');
          assertCleanChat();
          return getContext().chat;
        }
        async function deleteMessage(id,swipeDeletionIndex) {
          const rows=editableChat(), item=rows.at(-1);
          if(swipeDeletionIndex!=null || !item || ![rows.length-1,String(rows.length-1)].includes(id) ||
             item.sequence===0 || readOnlyMessage(item) || item.is_system || !item.turn_id)
            throw new Error('Remove only a final standalone plugin message after native approval');
          // The transcript reviewer also checks ownership and compares the
          // expected native tip. Announce deletion only after its receipt.
          const epoch=transcriptEpoch;
          rows.pop();
          try {
            if(!await saveChat())throw new Error('Message was not removed');
          } catch(error) {
            if(epoch===transcriptEpoch && rows.length===transcriptBase.length-1)restoreTranscript(rows);
            throw error;
          }
          swipe.refresh();
          await events.emit(types.MESSAGE_DELETED ?? 'message_deleted',rows.length);
        }
        async function saveReply(options,...legacy) {
          const input=dictionary(options)?options:{type:options,getMessage:legacy[0],fromStreaming:legacy[1],
            title:legacy[2],swipes:legacy[3],reasoning:legacy[4],imageUrls:legacy[5],reasoningSignature:legacy[6]};
          const {type='normal',getMessage,fromStreaming=false,title='',swipes=[],reasoning='',imageUrls=[],
            reasoningSignature=null}=input;
          const rows=editableChat(), last=rows.at(-1);
          if(typeof getMessage!=='string' || !getMessage.trim() || !['normal','append','continue','appendFinal'].includes(type) ||
             typeof title!=='string' || typeof reasoning!=='string' || !Array.isArray(swipes) || swipes.length ||
             !Array.isArray(imageUrls) || imageUrls.length || reasoningSignature!=null)
            throw new Error('Use the native generation flow for multiple candidates, media or signed reasoning');
          const extra={};
          if(title)extra.title=title;
          if(reasoning)extra.reasoning=reasoning;
          if(type==='normal') {
            await createChatMessages([{role:'assistant',name:currentCharacterName(),mes:getMessage,extra}]);
          } else {
            if(!last?.turn_id || last.is_user || last.is_system || !last.sequence || readOnlyMessage(last))
              throw new Error('No editable final reply');
            const epoch=transcriptEpoch;
            last.mes=last.message=type==='appendFinal'?getMessage:(last.mes ?? last.message)+getMessage;
            if(Object.keys(extra).length)last.extra={...last.extra,...extra};
            try {
              if(!await saveChat())throw new Error('Reply was not saved');
            } catch(error) {
              if(epoch===transcriptEpoch)restoreTranscript(rows);
              throw error;
            }
          }
          const index=rows.length-1;
          if(!fromStreaming) {
            await events.emit(types.MESSAGE_RECEIVED ?? 'message_received',index,type);
            await events.emit(types.CHARACTER_MESSAGE_RENDERED ?? 'character_message_rendered',index,type);
          }
          swipe.refresh();
          return {type,getMessage};
        }
        const noticeKey='yuejing_panel_notices';
        function paintNotices() {
          if(!window.document?.body)return;
          const notes=metadata[noticeKey];
          let area=document.getElementById?.('yj-system-notices');
          if(!area && Array.isArray(notes) && notes.length && document.body && document.createElement) {
            area=element('section','yj-system-notices');
            area.id='yj-system-notices';
            area.setAttribute('role','status');
            area.setAttribute('aria-label','插件提示');
            document.body.appendChild(area);
          }
          if(!area)return;
          const visible=(Array.isArray(notes)?notes:[]).flatMap(note=>{
            if(typeof note?.mes!=='string')return [];
            const row=element('div','mes is_system');
            row.appendChild(element('strong','ch_name','插件提示'));
            row.appendChild(element('div','mes_text',note.mes));
            return [row];
          });
          area.replaceChildren(...visible);
          area.hidden=!visible.length;
        }
        async function sendSystemMessage(type,text,extra={}) {
          if(typeof text!=='string' || !text.trim() || !dictionary(extra) || typeof type!=='string' ||
             !window.document?.body || !document.createElement)throw new Error('Provide a text notice for this panel');
          const notes=metadata[noticeKey] ?? [];
          if(!config.session || !checkpoint.revision || !hasBoundCharacterSelection() || readOnlyHistory ||
             config.manual || changing || !Array.isArray(notes))throw new Error('Panel notices unavailable');
          const next=notes.concat({type,mes:text,extra:copy(extra)});
          metadata[noticeKey]=next;
          if(!await queueMetadata(false) || !sameJSON(checkpoint.data[noticeKey],next))
            throw new Error('Panel notice was not saved');
          // Display these next to the transcript. They must never become
          // assistant replies, the user's input or privileged model prompts.
          paintNotices();
        }
        refreshPanelNotices=paintNotices;
        if(window.document?.body)paintNotices();
        else window.__yjHostDOMReady?.then(paintNotices);
        async function writeExtensionFieldBulk(avatars,key,value,{filterPath}={}) {
          if(avatars!=null && !Array.isArray(avatars))throw new TypeError('Expected a list of avatars');
          const result={updated:[],failed:[],skipped:[]};
          const targets=[...new Set(avatars?.length?avatars:roster.map(item=>item.avatar))];
          if(!targets.length)return result;
          if(typeof key!=='string' || !usableKey(key) || value===undefined || !hasBoundCharacterSelection() ||
             config.manual || readOnlyHistory || changing ||
             (filterPath!=null && !/^data\.extensions\.[^.\[\]]+$/.test(filterPath)))
            throw new Error('Only shared character extension fields can be updated');
          const filter=filterPath?.slice('data.extensions.'.length) ?? (value===UNSET_VALUE?key:null);
          for(const avatar of targets) {
            // Other group members are name projections. Do not discover or
            // infer their field values from a condition supplied by a page.
            if(!avatar || avatar!==cardSettings?.avatar || avatar!==cardOwner?.avatar ||
               !hasBoundCharacterSelection() || !cardFieldAPI.writeExtensionField) {
              result.failed.push(avatar);
              continue;
            }
            if(filter && !own(cardOwner.data.extensions,filter)) {
              result.skipped.push(avatar);
              continue;
            }
            try {
              await cardFieldAPI.writeExtensionField(chid,key,value);
              const live=cardOwner.data.extensions;
              if(!hasBoundCharacterSelection() || (value===UNSET_VALUE?own(live,key):!sameJSON(live[key],value)))
                throw new Error('Field changed during write');
              result.updated.push(avatar);
            } catch (_) {result.failed.push(avatar);}
          }
          return result;
        }
        function shouldSendOnEnter() {
          const preference=Number(powerUser.send_on_enter ?? 0);
          if(preference!==0)return preference===1;
          return !(window.__stTimeModule.isMobile?.() ?? true);
        }
        function getCharacterSource(id=selectedID) {
          const entry=memberAt(id);
          if(!entry || characterPageRetired || entry.row!==cardOwner)return '';
          const data=entry.row.data?.extensions || {};
          const segments=value=>String(value).split('/').map(encodeURIComponent).join('/');
          if(typeof data.chub?.full_path==='string' && data.chub.full_path)
            return 'https://chub.ai/characters/'+segments(data.chub.full_path);
          if(typeof data.pygmalion_id==='string' && data.pygmalion_id)
            return 'https://pygmalion.chat/'+encodeURIComponent(data.pygmalion_id);
          if(typeof data.github_repo==='string' && data.github_repo)
            return 'https://github.com/'+segments(data.github_repo);
          if(typeof data.source_url==='string' && data.source_url) {
            try {
              const url=new URL(data.source_url);
              if(['https:','http:'].includes(url.protocol) && !url.username && !url.password)return data.source_url;
            } catch (_) {}
          }
          const realm=data.risuai?.source?.[0];
          return typeof realm==='string' && realm.startsWith('risurealm:')?
            'https://realm.risuai.net/character/'+encodeURIComponent(realm.slice(10)):'';
        }
        async function unshallowGroupMembers(id) {
          requireGroup(id);
          for(let i=0;i<roster.length;i++) {
            const item=rosterMember(i);
            if(!item || (item.row.shallow && item.row!==cardOwner))
              throw new Error('Full cards of other speakers are not shared');
            // The cast payload is already the complete authorized projection.
            if(item.row===cardOwner && item.row.shallow) {
              if(!config.catalog?.card)throw new Error('No character card shared');
              for(const key of fields) {
                if(!own(originalCard,key))continue;
                item.row[key] ??= copy(originalCard[key]);
                item.row.data[key] ??= copy(originalCard[key]);
              }
              item.row.shallow=false;
            }
          }
        }
        let swipeHidden=false, countersHidden=false, swipeState='none';
        function swipeAllowed() {
          const row=getContext().chat?.at(-1);
          return !swipeHidden && swipeState==='none' && !changing && !reading && !busy() && !scheduled &&
            ownerPage() && !!checkpoint.revision && !!row?.turn_id && row.sequence>0 && !row.is_user &&
            !row.is_system && !row.is_hidden && !readOnlyMessage(row);
        }
        async function swipeTo(_event,direction,options={}) {
          const rows=getContext().chat, last=rows?.at(-1);
          if(!['left','right'].includes(direction) || !swipeAllowed() ||
             (options.message!=null && options.message!==last) ||
             (options.forceMesId!=null && options.forceMesId!==rows.length-1))
            throw new Error('Only the current editable final reply can be changed');
          const ordinal=options.forceSwipeId;
          if(ordinal!=null && (!Number.isSafeInteger(ordinal) || ordinal<0))
            throw new RangeError('Invalid candidate number');
          if(ordinal===last.swipe_id)return;
          assertCleanChat();
          swipeState='swiping';
          try {
            await change('swipe',{revision:checkpoint.revision,tip:last.turn_id,direction,
              ...(ordinal==null?{}:{ordinal})});
            await events.emit(types.MESSAGE_SWIPED,rows.length-1);
          } finally {swipeState='none';}
        }
        function hideSwipeButtons({hideCounters=false}={}) {
          swipeHidden=true;
          countersHidden=!!hideCounters;
          const parent=window.document?.getElementById?.('chat');
          for(const node of parent?.querySelectorAll?.('.swipe_left,.swipe_right,.swipes-counter') || [])
            node.hidden=countersHidden || !node.classList.contains('swipes-counter');
          if(swipePreview)swipePreview.hidden=countersHidden;
        }
        const swipe={
          left:(event,options)=>swipeTo(event,'left',options),
          right:(event,options)=>swipeTo(event,'right',options),to:swipeTo,
          show:showSwipeButtons,hide:hideSwipeButtons,isAllowed:swipeAllowed,state:()=>swipeState,
          refresh(){if(swipeHidden)hideSwipeButtons({hideCounters:countersHidden});else showSwipeButtons();}
        };
        const createCharacterData={avatar:null,alternate_greetings:[],extensions:{},extra_books:[],talkativeness:0.5,
          depth_prompt_depth:4,depth_prompt_role:'system'};
        for(const key of ['name','description','creator_notes','post_history_instructions','character_version',
          'system_prompt','tags','creator','personality','first_message','scenario','mes_example','world','depth_prompt_prompt'])
          createCharacterData[key]='';
        Object.assign(contextExtras,{renameChat,deleteMessage,updateChatMetadata,openCharacterChat,openGroupChat,
          sendSystemMessage,saveReply,writeExtensionFieldBulk,shouldSendOnEnter,createCharacterData,
          getCharacterSource,unshallowGroupMembers,swipe});
        Object.defineProperty(contextExtras,'menuType',{enumerable:true,get:()=>{
          const active=window.document?.getElementById?.('right-nav-panel');
          if(active?.open)return groupId?'group_edit':'characters';
          return bookForm && hasBoundCharacterSelection()?'character_edit':'';
        }});
        Object.assign(window.__stGroupModule,{openGroupChat,unshallowGroupMembers});
        window.__stExtensionsModule.writeExtensionFieldBulk=writeExtensionFieldBulk;
        window.__stTimeModule.shouldSendOnEnter=shouldSendOnEnter;
        Object.assign(scriptAPI,{renameChat,deleteMessage,updateChatMetadata,openCharacterChat,sendSystemMessage,
          saveReply,getCharacterSource,hideSwipeButtons,refreshSwipeButtons:swipe.refresh,isSwipingAllowed:swipeAllowed,
          swipe_left:swipe.left,swipe_right:swipe.right});
        // The built-in list works offline. Installed extensions can pass the
        // full array of Font Awesome aliases, including their own local icons.
        const symbols={star:'★',heart:'♥',bookmark:'🔖',book:'📖',dragon:'🐉',cat:'🐈',dog:'🐕',crow:'🐦',
          'wand-magic-sparkles':'🪄',feather:'🪶',moon:'☾',sun:'☀',cloud:'☁',fire:'🔥',snowflake:'❄',
          crown:'♛',gem:'♦',dice:'🎲',person:'♙',user:'👤',users:'👥',comments:'💬',pen:'✎',scroll:'📜',
          folder:'📁','folder-open':'📂',file:'📄',image:'🖼',camera:'📷',music:'♫',bell:'🔔',clock:'◷',
          calendar:'📅',map:'🗺',compass:'🧭',house:'⌂',gear:'⚙',code:'</>',terminal:'>_','puzzle-piece':'🧩',
          plus:'+',minus:'−',check:'✓',xmark:'×','magnifying-glass':'🔎',link:'🔗',lock:'🔒',key:'🔑',gift:'🎁'};
        function showFontAwesomePicker(customList=null) {
          if(!panelPresented || characterPageRetired)return Promise.resolve(null);
          if((customList!=null && !Array.isArray(customList)) || !window.document?.body || !document.createElement)
            return Promise.reject(new Error('Icon picker requires an interactive document and an icon list'));
          // Discover aliases already available from the extension's own CSS.
          // Inaccessible sheets are never fetched or copied into the host.
          const local=[], known=new Set();
          if(customList==null)for(const sheet of document.styleSheets || []) {
            let rules;
            try {rules=sheet.cssRules;} catch (_) {continue;}
            for(const rule of rules || []) {
              if(!rule.selectorText)continue;
              const names=[...rule.selectorText.matchAll(/\.(fa-[\w-]+)::?before\b/g)].map(match=>match[1]);
              if(!names.length || known.has(names[0]))continue;
              for(const name of names)known.add(name);
              local.push(names);
            }
          }
          const source=customList ?? local.concat(Object.keys(symbols).filter(name=>!known.has('fa-'+name)).map(name=>['fa-'+name]));
          const dialog=element('dialog','faPicker-container');
          dialog.setAttribute('aria-label','选择图标');
          dialog.style.cssText='max-width:90vw;max-height:80vh;overflow:auto;padding:1em;border:0;border-radius:16px';
          const input=element('input','text_pole faQuery');
          input.type='search'; input.placeholder='搜索图标'; input.setAttribute('aria-label',input.placeholder);
          const grid=element('div','faPicker');
          grid.style.cssText='display:grid;grid-template-columns:repeat(auto-fill,minmax(78px,1fr));gap:6px;margin-top:10px';
          const clear=element('button','','不使用图标'), cancel=element('button','','取消');
          for(const item of [input,clear,cancel,grid])dialog.appendChild(item);
          return new Promise(resolve=>{
            let finished=false;
            const close=value=>{
              if(finished)return;
              finished=true;
              onPanelDismiss.delete(leave);
              dialog.remove();
              resolve(value);
            };
            const leave=()=>close(null);
            onPanelDismiss.add(leave);
            dialog.addEventListener('cancel',leave);
            dialog.addEventListener('close',leave);
            cancel.addEventListener('click',leave);
            clear.addEventListener('click',()=>close(''));
            const choices=[];
            for(const item of source) {
              const names=Array.isArray(item)?item:[item];
              if(!names.length || !names.every(name=>typeof name==='string' && /^fa-[\w-]+$/.test(name)))continue;
              const primary=names[0], label=primary.slice(3);
              const button=element('button','menu_button');
              button.title=names.join(', ');
              button.setAttribute('aria-label',primary);
              button.style.cssText='min-height:48px;overflow-wrap:anywhere';
              button.appendChild(element('span','fa-solid '+primary,known.has(primary)?'':symbols[label] || ''));
              button.appendChild(element('small','',label));
              button.addEventListener('click',()=>close(primary));
              choices.push({button,label:button.title.toLowerCase()});
              grid.appendChild(button);
            }
            input.addEventListener('input',()=>{
              const filter=input.value.trim().toLowerCase();
              for(const {button,label} of choices)button.hidden=!label.includes(filter);
            });
            document.body.appendChild(dialog);
            if(typeof dialog.showModal==='function')dialog.showModal();
            else dialog.setAttribute('open','');
            input.focus?.();
          });
        }
        // Some extensions set the player name without awaiting the result.
        function setReviewedUserName(...args) {
          const operation=setUserName(...args);
          operation.catch(notice);
          return operation;
        }
        Object.assign(scriptAPI,{deleteCharacter,getPastCharacterChats,printCharacters,reloadCurrentChat,
          saveCharacterDebounced,selectCharacterById,setUserName:setReviewedUserName,showSwipeButtons});
        window.__stTimeModule.favsToHotswap=favsToHotswap;
        window.__stUtilsModule.showFontAwesomePicker=showFontAwesomePicker;
      }
      window.__stPersonaModule={get user_avatar(){return currentUserAvatar();},getUserAvatars,setUserAvatar,
        persona_description_positions:personaPositions};
      window.__stPromptModule={INJECTION_POSITION:promptPositions,Prompt,PromptCollection};
      window.__stPresetModule={getPresetManager};
      window.__stStorageModule={accountStorage};
      window.__stTagsModule={tags,tag_map:tagMap,getTagKeyForEntity,importTags,tag_import_setting:tagOptions};
      Object.assign(contextExtras,{tags,tagMap,importTags,reloadWorldInfoEditor:reloadEditor,
        getWorldInfoNames:()=>catalog.names.slice()});
      const remoteAtInstall=window.__stAllowExternalNet===true;
      let importingContent=false;
      async function importFromExternalUrl(raw,{preserveFileName=null}={}) {
        if(typeof raw!=='string' || !/^https:\/\//i.test(raw) || /[\x00-\x1f\\]/.test(raw))
          throw new Error('请提供角色卡或世界书的 HTTPS 直链。阅境没有外部 UUID 查询服务。');
        const target=new URL(raw);
        if(!target.hostname || target.username || target.password || target.hash || target.pathname==='/')
          throw new Error('请使用无需登录的 HTTPS 文件直链');
        if(preserveFileName!=null && (typeof preserveFileName!=='string' || /[\/\\:\x00-\x1f]/.test(preserveFileName)))
          throw new Error('仅可指定文件名');
        if(!remoteAtInstall || window.__stAllowExternalNet!==true)
          throw new Error('插件外部联网已关闭。可从「故事配置」的「角色卡与世界书导入」选择本地文件。');
        if(!config.session || config.manual || readOnlyHistory || !hasBoundCharacterSelection() || importingContent)
          throw new Error('请在当前角色的扩展面板空闲时导入');
        importingContent=true;
        try {
          const request={type:'importFromExternalUrl',session:config.session,url:target.href};
          if(preserveFileName)request.preserveFileName=preserveFileName;
          const result=await call(request);
          if(result?.session!==config.session || !['character','lorebook'].includes(result.imported))
            throw new Error('未收到本局导入凭据');
          if(result.imported==='lorebook') {
            try {await updateWorldInfoList();}
            catch (_) {report('worldbookRefresh','host');}
          }
        } finally {importingContent=false;}
      }
      contextExtras.importFromExternalUrl=window.__stUtilsModule.importFromExternalUrl=importFromExternalUrl;
      window.__stAuthorsNoteModule={NOTE_MODULE_NAME:authorNoteKey,
        metadata_keys:{prompt:'note_prompt',interval:'note_interval',depth:'note_depth',position:'note_position',role:'note_role'},
        // A floor preview rebuilds the current note before a dry lore scan.
        // Keep this transient projection out of persistent plugin injections.
        setFloatingPrompt(){composeWorldNote(localPrompts,{},true);},
        get shouldWIAddPrompt(){return shouldIncludeAuthorNote();}};
      window.__stConstantsModule={IGNORE_SYMBOL:Symbol.for('ignore'),inject_ids:{
        STORY_STRING:'__STORY_STRING__',QUIET_PROMPT:'QUIET_PROMPT',DEPTH_PROMPT:'DEPTH_PROMPT',
        DEPTH_PROMPT_INDEX:index=>'DEPTH_PROMPT_'+index,CUSTOM_WI_DEPTH:'customDepthWI',
        CUSTOM_WI_DEPTH_ROLE:(depth,role)=>'customDepthWI_'+depth+'_'+role,CUSTOM_WI_OUTLET:key=>'customWIOutlet_'+key
      }};
      // Tavern callers pass a *copy* of the floor and its already processed
      // text. A URL in message metadata does not grant access to a file.
      async function appendFileContent(message,text) {
        const extra=message?.extra;
        if(!extra || typeof extra!=='object')return text;
        const files=Array.isArray(extra.files)?extra.files:(extra.file?[extra.file]:[]);
        if(!files.length) {
          if(extra.fileLength>=0)delete extra.fileLength;
          return text;
        }
        const parts=[];
        for(const file of files) {
          if(typeof file?.text!=='string' || (!file.text && file.url))
            throw new Error('消息附件没有可用的文本，无法从地址读取。请先将附件内容加入本局消息。');
          if(file.text)parts.push(file.text);
        }
        const prefix=parts.join('\n\n')+'\n\n';
        extra.fileLength=prefix.length;
        return prefix+text;
      }
      window.__stChatsModule={appendFileContent};
      // Work on the caller's message. Rendering a file or changing the
      // gallery selection does not edit the native transcript or upload it.
      function getMediaDisplay(message) {
        return (message?.extra?.media_display || powerUser.media_display)==='gallery'?'gallery':'list';
      }
      function getMediaIndex(message) {
        const extra=message?.extra, index=extra?.media_index;
        return Array.isArray(extra?.media) && Number.isInteger(index) && index>=0 && index<extra.media.length?index:0;
      }
      {
        const mediaElements={image:'img',audio:'audio',video:'video'};
        const formats={IMAGE:'image',VIDEO:'video',AUDIO:'audio',getFromMime(value) {
          const type=String(value).split('/')[0];
          return own(mediaElements,type) && String(value).includes('/')?type:null;
        }};
        Object.assign(window.__stConstantsModule,{MEDIA_TYPE:formats,MEDIA_DISPLAY:{LIST:'list',GALLERY:'gallery'},
          SCROLL_BEHAVIOR:{ADJUST:'adjust',KEEP:'keep',NONE:'none'}});
        function ensureMessageMediaIsArray(message) {
          const extra=message?.extra;
          if(!dictionary(extra))return;
          function migrate(key,target,read,write) {
            const field=Object.getOwnPropertyDescriptor(extra,key);
            if(field?.get || (field && !(field.writable && field.configurable && field.enumerable)))return;
            if(field) {
              if(!Array.isArray(extra[target]))extra[target]=[];
              write(field.value);
            }
            Object.defineProperty(extra,key,{enumerable:false,configurable:false,
              get(){if(Array.isArray(this[target]))return read(this[target]);},set(){}});
          }
          migrate('file','files',list=>list[0],file=>{if(file)extra.files.push(file);});
          if(Array.isArray(extra.image_swipes)) {
            if(!Array.isArray(extra.media))extra.media=[];
            for(const url of extra.image_swipes)if(typeof url==='string' && url) {
              extra.media.push({type:'image',url});
              extra.media_display='gallery';
            }
            delete extra.image_swipes;
          }
          for(const type of ['image','video']) {
            migrate(type,'media',list=>list.find(item=>item?.type===type)?.url,url=>{
              if(typeof url!=='string' || !url)return;
              extra.media.push({type,url});
              if(type!=='image')return;
              const seen=new Set();
              extra.media=extra.media.filter(item=>{
                if(seen.has(item?.url))return false;
                seen.add(item?.url);
                return true;
              });
              if(extra.media_display==='gallery')extra.media_index=extra.media.findIndex(item=>item?.url===url);
            });
          }
        }
        function approvedSource(item) {
          if(!item || !own(mediaElements,item.type) || typeof item.url!=='string')
            throw new Error('Unsupported message attachment');
          // Don't parse or lowercase an entire base64 image on every redraw.
          const prefix='data:'+item.type+'/';
          if(item.url.slice(0,prefix.length).toLowerCase()===prefix)return item.url;
          const url=new URL(item.url);
          if(url.protocol==='blob:' || url.protocol==='yuejing-st:')return url.href;
          if(remoteAtInstall && window.__stAllowExternalNet===true && url.protocol==='https:' &&
             !url.username && !url.password)return url.href;
          throw new Error('This media source is unavailable on the current page');
        }
        function afterLoad(nodes,done,layoutOnly=false) {
          let count=nodes.length;
          for(const node of nodes) {
            const image=node.tagName==='IMG', event=image?'load':layoutOnly?'loadedmetadata':'loadeddata';
            function finish(result) {
              node.removeEventListener(event,finish);
              node.removeEventListener('error',finish);
              if(result?.type==='error')node.classList.add('error');
              if(--count===0)done();
            }
            if(image?node.complete:node.readyState>=(layoutOnly?1:2) || !!node.error)finish();
            else {
              node.addEventListener(event,finish);
              node.addEventListener('error',finish);
            }
          }
        }
        let scrollRequest=0;
        function scrollOnMediaLoad() {
          const chat=document.getElementById?.('chat'), request=++scrollRequest, started=Date.now();
          if(!chat?.querySelectorAll)return;
          const nodes=chat.querySelectorAll('.mes_block img,.mes_block video,.mes_block audio'), top=chat.scrollTop;
          afterLoad(nodes,()=>{
            if(request===scrollRequest && chat.scrollTop===top && Date.now()-started<=1000 && document.getElementById('chat')===chat)
              scriptAPI.scrollChatToBottom({waitForFrame:true});
          });
        }
        const displays=new WeakMap(), renders=new WeakMap();
        function appendMediaToMessage(message,element,behavior='adjust') {
          ensureMessageMediaIsArray(message);
          const row=element?.querySelector?element:element?.[0] || element?.get?.(0);
          if(!row?.querySelector || row.ownerDocument!==document)throw new Error('Expected a local message element');
          const extra=message?.extra || {}, media=Array.isArray(extra.media)?extra.media:[];
          const files=Array.isArray(extra.files)?extra.files:[];
          const display=getMediaDisplay(message), selected=getMediaIndex(message);
          const indices=display==='gallery' && media.length?[selected]:Array.from(media.keys());
          const sources=indices.map(index=>approvedSource(media[index]));
          const signature=[display,selected,media.length,extra.inline_image,
            indices.map((index,i)=>[media[index].type,sources[i],media[index].title]),
            files.map(file=>[file?.name,file?.size])];
          const previous=renders.get(row);
          if(indices.length && previous?.media===media && previous.extra===extra && sameJSON(previous.signature,signature) &&
             previous.nodes.every(node=>row.contains(node) && !node.classList.contains('error')))return;
          const chat=document.getElementById?.('chat'), start=chat?.scrollTop, height=chat?.scrollHeight;
          const render={media,extra,signature,nodes:[]};
          renders.set(row,render);
          function adjust() {
            if(!chat || !chat.contains(row) || renders.get(row)!==render || behavior==='none' || chat.scrollTop!==start)return;
            chat.scrollTop=behavior==='keep'?start:start+(chat.scrollHeight-height);
          }
          function add(parent,type,css,text) {
            const node=document.createElement(type);
            node.className=css;
            if(text!=null)node.textContent=String(text);
            parent.appendChild(node);
            return node;
          }
          function wrapper(css) {
            const existing=row.querySelector('.'+css);
            if(existing){existing.replaceChildren();return existing;}
            return add(row.querySelector('.mes_block') || row,'div',css);
          }
          const area=wrapper('mes_media_wrapper'), docs=wrapper('mes_file_wrapper'), nodes=render.nodes;
          if(media.length)row.setAttribute('data-media-display',display);
          else row.removeAttribute('data-media-display');
          const content=row.querySelector('.mes_text'), hide=media.length>0 && extra.inline_image===false;
          if(content) {
            content.classList.toggle('inline_media',hide);
            if(hide && !displays.has(content)) {
              displays.set(content,content.style.display);
              content.style.display='none';
            } else if(!hide && displays.has(content)) {
              content.style.display=displays.get(content);
              displays.delete(content);
            }
          }
          for(const [index,file] of files.entries()) {
            const box=add(docs,'div','mes_file_container');
            box.dataset.index=String(index);
            add(box,'span','mes_file_name',file?.name);
            if(Number.isFinite(file?.size))add(box,'span','mes_file_size',' '+file.size+' B');
          }
          for(const [position,index] of indices.entries()) {
            const item=media[index], type=mediaElements[item.type];
            const box=add(area,'div','mes_'+type+'_container');
            box.dataset.index=String(index);
            const player=add(box,type,'mes_'+type);
            player.style.maxWidth='100%';
            if(type==='img')player.alt=String(item.title || '');
            else {player.controls=true;player.preload='metadata';}
            player.src=sources[position];
            nodes.push(player);
            if(display==='gallery') {
              box.classList.add('img_swipes');
              const nav=add(box,'div','mes_img_swipes');
              function arrow(delta,css,label) {
                const button=add(nav,'button',css,label);
                button.type='button';
                button.disabled=media.length<2;
                button.onclick=()=>{
                  if(renders.get(row)!==render)return;
                  const next=(index+media.length+delta)%media.length;
                  try {
                    approvedSource(media[next]);
                    extra.media_index=next;
                    appendMediaToMessage(message,row,'keep');
                  } catch(error){window.toastr?.warning?.(error.message);}
                };
              }
              arrow(-1,'mes_img_swipe_left','上一项');
              add(nav,'span','mes_img_swipe_counter',(selected+1)+'/'+media.length);
              arrow(1,'mes_img_swipe_right','下一项');
            }
          }
          if(nodes.length)afterLoad(nodes,adjust,true);
          else adjust();
        }
        const api={appendMediaToMessage,ensureMessageMediaIsArray,getMediaDisplay,getMediaIndex,scrollOnMediaLoad};
        Object.assign(contextExtras,api);
        Object.assign(window.__stScriptModule,api);
      }
      {
        // Scraped files stay on this page until an interactive export or a
        // reviewed addition to the current branch's native data bank.
        const scrapers=new Set(), debugActions=new Set();
        const usable=()=>config.session && !config.manual && !readOnlyHistory && hasBoundCharacterSelection();
        function field(parent,type,label) {
          const element=document.createElement(type);
          if(type==='button')element.type='button';
          if(label!=null)element.textContent=String(label);
          parent.appendChild(element);
          return element;
        }
        function showFiles(parent,files) {
          if(!Array.isArray(files) || !files.every(file=>file instanceof Blob && typeof file.name==='string'))
            throw new Error('Expected files from the data bank scraper');
          parent.replaceChildren();
          if(!files.length)return;
          field(parent,'p','采集结果暂存在本页。可导出文件，或把选中的文本加入本局资料库。');
          const revision=characterRevision;
          for(const file of files) {
            const line=field(parent,'details');
            const current=()=>usable() && line.isConnected && revision===characterRevision;
            field(line,'summary',file.name+' · '+file.size+' B');
            const download=field(line,'button','导出文件');
            download.onclick=event=>{
              if(event.isTrusted && current())safeDownload(file,file.name,file.type);
            };
            if(/^text\/|^application\/json\b/i.test(file.type) || /\.(?:txt|md|json|jsonl|csv)$/i.test(file.name)) {
              const preview=field(line,'button','查看文本');
              const save=field(line,'button','存入本局资料库');
              const status=field(line,'span');
              status.setAttribute('role','status');
              let reading;
              async function read() {
                const data=new Uint8Array(await file.arrayBuffer());
                const encoding=data[0]===255 && data[1]===254?'utf-16le':data[0]===254 && data[1]===255?'utf-16be':'utf-8';
                const text=new TextDecoder(encoding,{fatal:true}).decode(data);
                if(!text.trim() || text.includes('\0'))throw new Error('无有效正文');
                return text;
              }
              async function content() {
                try {return await (reading ??= read());}
                catch (_) {reading=null;throw new Error('请选择 UTF-8 或带字节序标记的 UTF-16 文本');}
              }
              preview.onclick=async event=>{
                if(!event.isTrusted || !current() || preview.disabled)return;
                preview.disabled=true;
                try {
                  const text=await content();
                  if(current())field(line,'pre',text).style.whiteSpace='pre-wrap';
                } catch (error) {preview.disabled=false;status.textContent=error.message;}
              };
              save.onclick=async event=>{
                if(!event.isTrusted || save.disabled)return;
                save.disabled=true;
                status.textContent=' 等待确认…';
                try {
                  if(!current())throw new Error('角色已切换，请重新采集');
                  const text=await content();
                  if(!current())throw new Error('角色已切换，请重新采集');
                  const result=await call({type:'saveDataBankText',session:config.session,name:file.name,text});
                  if(result?.imported!=='dataBank' || result?.session!==config.session)
                    throw new Error('未收到本局资料库保存凭据');
                  save.textContent='已加入本局资料库';
                  status.textContent=' 可在「资料库与引用」查看';
                } catch(error) {
                  save.disabled=false;
                  status.textContent=' '+(error?.message || '资料未保存');
                }
              };
            }
          }
        }
        function showAction(id,name,description,action,scraper) {
          function mount() {
            const parent=document.getElementById?.('extensions_settings');
            if(!parent || !document.createElement)throw new Error('Extension tools require the interactive panel');
            const group=field(parent,'details');
            group.className='inline-drawer';
            group.dataset[scraper?'scraperId':'functionId']=id;
            field(group,'summary',(scraper?'资料采集 · ':'调试 · ')+String(name || id));
            if(description)field(group,'p',description);
            const button=field(group,'button',scraper?'采集到本页':'运行');
            const status=field(group,'span');
            status.setAttribute('role','status');
            const output=field(group,'div');
            button.onclick=async event=>{
              if(!event.isTrusted || button.disabled)return;
              button.disabled=true;
              status.textContent=' 处理中…';
              const revision=characterRevision;
              const current=()=>usable() && revision===characterRevision && group.isConnected;
              try {
                if(!current())throw new Error('请在本局当前角色的扩展面板运行');
                if(scraper && !await action.isAvailable())throw new Error('当前页面无法使用此采集器');
                if(!current())throw new Error('角色已切换');
                const result=await (scraper?action.scrape():action());
                if(!current())throw new Error('角色已切换');
                if(scraper)showFiles(output,result);
                status.textContent=scraper?' 本次获得 '+result.length+' 个文件':' 已完成';
              } catch(error) {
                status.textContent=' '+(error?.message || '操作未完成');
              } finally {button.disabled=false;}
            };
          }
          if(document.readyState==='loading') {
            document.addEventListener('DOMContentLoaded',()=>{
              try {mount();} catch (_) {report('extensionTools','host');}
            },{once:true});
          } else mount();
        }
        async function registerDataBankScraper(scraper) {
          const id=scraper?.id;
          if(typeof id!=='string' || !id || typeof scraper.scrape!=='function' || typeof scraper.isAvailable!=='function')
            throw new TypeError('Expected a scraper with id, isAvailable and scrape');
          if(scrapers.has(id))return;
          scrapers.add(id);
          try {
            if(scraper.init!=null)await scraper.init();
            showAction(id,scraper.name,scraper.description,scraper,true);
          } catch(error) {scrapers.delete(id);throw error;}
        }
        function registerDebugFunction(id,name,description,action) {
          if(typeof id!=='string' || !id || typeof action!=='function')throw new TypeError('Expected a debug function and id');
          if(debugActions.has(id))return;
          showAction(id,name,description,action,false);
          debugActions.add(id);
        }
        Object.assign(contextExtras,{registerDataBankScraper,registerDebugFunction});
        window.__stPowerUserModule.registerDebugFunction=registerDebugFunction;
      }
      window.__stRequestModule={ChatCompletionService,TextCompletionService:contextExtras.TextCompletionService};
      Object.assign(window.__stScriptModule,scriptAPI,{extractMessageFromData,generateRawData:contextExtras.generateRawData,
        sendGenerationRequest:contextExtras.sendGenerationRequest,sendStreamingRequest:contextExtras.sendStreamingRequest});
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
      // Plain localization and helpers used by built extensions. A package
      // can contribute translations only from its own installed JSON files.
      const localeStrings=Object.create(null);
      const getCurrentLocale=()=>String(window.navigator?.language || 'en').toLowerCase();
      function addLocaleData(language,values) {
        const locale=getCurrentLocale(), code=String(language || '').toLowerCase();
        if (code!==locale && code!==locale.split('-')[0]) return;
        for (const [key,value] of Object.entries(values || {})) {
          if (typeof value==='string') localeStrings[key]=value;
        }
      }
      const translate=(text,key)=>localeStrings[key ?? text] ?? text;
      function localize(strings,...args) {
        if (!Array.isArray(strings)) return translate(String(strings));
        const key=strings.map((s,i)=>s+(i<args.length?'$'+'{'+i+'}':'')).join('');
        return translate(key).replace(/\$\{(\d+)\}/g,(match,i)=>i<args.length?String(args[i]):match);
      }
      async function loadLocale(item) {
        const paths=item.manifest?.locales;
        if (!paths || !item.bundleRoot) return;
        const language=getCurrentLocale();
        const path=paths[language] ?? paths[language.split('-')[0]];
        if (!path || typeof path!=='string') return;
        const key=filePath(item,path);
        if (!item.paths?.includes(key)) return;
        try {
          const url=item.bundleRoot+key.split('/').map(encodeURIComponent).join('/');
          const response=await window.__yjAssetResponse(url);
          if (!response?.ok) throw new Error('Missing local translation');
          addLocaleData(language,await response.json());
        } catch (_) { report('asset',item.id); }
      }
      function extractReasoningFromData(data, options={}) {
        const oai=window.__stOpenAIModule?.oai_settings || {};
        const api=options.mainApi ?? window.__stScriptModule.main_api ?? 'openai';
        if (api==='textgenerationwebui') return data?.thinking ?? data?.choices?.[0]?.reasoning ?? '';
        if (api!=='openai' || !(options.ignoreShowThoughts || oai.show_thoughts)) return '';
        const message=data?.choices?.[0]?.message ?? data?.choices?.[0]?.delta;
        const plain=message?.reasoning_content ?? message?.reasoning;
        if(typeof plain==='string') return plain;
        const parts=data?.responseContent?.parts ?? data?.candidates?.[0]?.content?.parts ?? data?.content;
        if(Array.isArray(parts)) return parts.flatMap(row=>{
          if(row?.type==='thinking' && typeof row.thinking==='string')return [row.thinking];
          if(row?.thought && typeof row.text==='string')return [row.text];
          return [];
        }).join('\n\n');
        const thoughts=message?.content?.[0]?.thinking;
        return Array.isArray(thoughts)?thoughts.map(x=>x?.text).filter(Boolean).join('\n\n'):'';
      }
      // Standard SSE transform. Preserve a split CRLF and partial UTF-8
      // characters between input chunks. No network or model is started here.
      class EventSourceStream {
        constructor() {
          const decoder=new TextDecoder();
          let rest='', id='', type='', data=[];
          function line(text,controller) {
            if(text==='') {
              if(data.length) controller.enqueue(new MessageEvent(type || 'message',{data:data.join('\n'),lastEventId:id}));
              type='';data=[];
              return;
            }
            if(text[0]===':')return;
            const split=text.indexOf(':');
            const field=split<0?text:text.slice(0,split);
            const value=split<0?'':text.slice(split+1).replace(/^ /,'');
            if(field==='data') data.push(value);
            else if(field==='event') type=value;
            else if(field==='id' && !value.includes('\0')) id=value;
          }
          function feed(chunk,controller,done=false) {
            rest+=chunk;
            let start=0;
            for(let i=0;i<rest.length;i++){
              if(rest[i]!=='\r' && rest[i]!=='\n') continue;
              if(!done && rest[i]==='\r' && i===rest.length-1) break;
              line(rest.slice(start,i),controller);
              if(rest[i]==='\r' && rest[i+1]==='\n') i++;
              start=i+1;
            }
            rest=rest.slice(start);
          }
          const stream=new TransformStream({
            transform(chunk,controller) {
              feed(typeof chunk==='string'?chunk:decoder.decode(chunk,{stream:true}),controller);
            },
            flush(controller) {feed(decoder.decode(),controller,true);}
          });
          this.readable=stream.readable;
          this.writable=stream.writable;
        }
      }
      async function renderTemplateAsync(name,data={}) {
        if (String(name)==='macros') {
          const rows=MacroRegistry.getAllMacros({excludeAliases:true}).map(row=>
            '<li><tt>{{'+htmlEscape(row.name)+'}}</tt> <span>'+htmlEscape(String(row.description || ''))+'</span></li>');
          return '<div>Macros</div><ul>'+rows.join('')+'</ul>';
        }
        const route=assetRoute(String(name));
        if (route) {
          const [item,path]=route;
          const relative=item.manifestRoot?path.slice(item.manifestRoot.length+1):path;
          if(own(item.templates || {},path))return renderExtensionTemplate(item.folder || item.name,relative,data);
        }
        throw new Error('Template is not available in this host');
      }
      window.__stI18nModule={getCurrentLocale,addLocaleData,t:localize,translate};
      window.__stTokenizersModule={tokenizers,getTokenizerModel,getTextTokens,decodeTextTokens,
        getTextTokensAsync:async (...args)=>getTextTokens(...args),
        decodeTextTokensAsync:async (...args)=>decodeTextTokens(...args),
        getTokenCount,getTokenCountAsync,
        getLocalEncoding:(model)=>encodingName(tokenizers.BEST_MATCH,model) ?? null};
      Object.assign(contextExtras,{tokenizers,getTokenizerModel,getTextTokens,getTokenCount});
      const defaultReasoningTemplate=Object.freeze({name:'Think XML',prefix:'<think>',suffix:'</think>',separator:'\n',
        auto_parse:false,auto_expand:false,show_hidden:false,add_to_prompts:false,max_additions:1});
      function getReasoningTemplateByName(name) {
        if(name && name===powerUser.reasoning?.name)return copy(powerUser.reasoning);
        if(name===defaultReasoningTemplate.name)return {...defaultReasoningTemplate};
        throw new Error('Unknown reasoning template');
      }
      function parseReasoningFromString(input,{strict=true}={},template=null) {
        const {prefix,suffix}=template ?? powerUser.reasoning ?? defaultReasoningTemplate;
        if(!prefix || !suffix)return null;
        const original=String(input), start=original.indexOf(prefix);
        const end=start<0?-1:original.indexOf(suffix,start+prefix.length);
        const before=original.slice(0,start);
        if(end<0 || strict && before.trim())return {reasoning:'',content:original};
        const text=value=>powerUser.trim_spaces?value.trim():value;
        return {reasoning:text(original.slice(start+prefix.length,end)),
          content:text((strict?'':before)+original.slice(end+suffix.length))};
      }
      // Use the live projected message only. A position from a removed node,
      // a hidden turn or another speaker's hearing projection grants no text.
      function updateReasoningUI(message,{reset=false}={}) {
        const target=typeof message==='number'?null:message?.[0] || message;
        const raw=target?target.getAttribute?.('mesid'):message;
        if(raw==null || raw==='')return;
        const id=Number(raw);
        if(!Number.isSafeInteger(id) || id<0)return;
        const row=document.getElementById?.('chat')?.querySelector?.('.mes[mesid="'+id+'"]');
        if(!row || target && target!==row)return;
        const block=row.querySelector('.mes_block');
        if(!block)return;
        const entry=getContext().chat?.[id];
        const extra=!reset && entry && !entry.is_hidden && !entry.hidden && !entry.is_hearing_projection && !entry.is_system
          ?entry.extra || {}:{};
        const visible=extra.reasoning_display_text ?? extra.reasoning;
        const content=typeof visible==='string'?(powerUser.trim_spaces?visible.trim():visible):'';
        const duration=Number(extra.reasoning_duration);
        const seconds=Number.isFinite(duration) && duration>0?duration/1000:0;
        const state=extra.reasoning?'done':seconds?'hidden':'none';
        const hasContent=state==='done' && !!content.trim();
        row.classList?.toggle('reasoning',state!=='none');
        if(state==='none')delete row.dataset.reasoningState;
        else row.dataset.reasoningState=state;
        let details=block.querySelector('.mes_reasoning_details');
        if(!details && state==='none')return;
        function add(parent,tag,css) {
          const node=document.createElement(tag);
          node.className=css;
          parent.appendChild(node);
          return node;
        }
        if(!details) {
          details=add(block,'details','mes_reasoning_details');
          const text=block.querySelector('.mes_text');
          if(text?.parentNode===block)block.insertBefore(details,text);
        }
        const header=details.querySelector('.mes_reasoning_header') || add(details,'summary','mes_reasoning_header');
        const title=header.querySelector('.mes_reasoning_header_title') || add(header,'span','mes_reasoning_header_title');
        const body=details.querySelector('.mes_reasoning') || add(details,'div','mes_reasoning');
        details.dataset.state=state;
        if(extra.reasoning_type)details.dataset.type=extra.reasoning_type;
        else delete details.dataset.type;
        if(hasContent)details.dataset.hasContent='true';
        else delete details.dataset.hasContent;
        for(const node of [details,title]) {
          if(state==='none')delete node.dataset.duration;
          else node.dataset.duration=seconds?String(seconds):'unknown';
        }
        title.textContent=seconds?'思考用时 '+seconds+' 秒':'思考';
        body.textContent=hasContent?content:'';
        details.hidden=state==='none' || !hasContent && !powerUser.reasoning?.show_hidden;
        if(!hasContent)details.open=false;
        else if(powerUser.reasoning?.auto_expand)details.open=true;
      }
      const reasoningAPI={getReasoningTemplateByName,parseReasoningFromString,updateReasoningUI};
      Object.assign(contextExtras,reasoningAPI);
      window.__stReasoningModule={extractReasoningFromData,...reasoningAPI};
      window.__stSSEModule={default:EventSourceStream,EventSourceStream,getEventSourceStream:()=>new EventSourceStream()};
      window.__stTemplatesModule={...templateAPI,renderTemplateAsync};
      {
        // Keep the module contract separate from TavernHelper's -1 sentinel.
        window.__stMacrosModule.getLastMessageId = (options = {}) => {
          const chat = getContext().chat;
          const skipPending = options.exclude_swipe_in_propress ?? true;
          for (let index = chat.length - 1; index >= 0; --index) {
            const row = chat[index];
            if (skipPending && row.swipes && row.swipe_id >= row.swipes.length) continue;
            if (!options.filter || options.filter(row)) return index;
          }
          return null;
        };

        window.__stTimeModule.isMobile = () => {
          const nav = window.navigator;
          if (nav?.userAgentData?.mobile || /iPhone|iPad|iPod|Android|Mobile/i.test(nav?.userAgent || '')) return true;
          if (nav?.platform === 'MacIntel' && nav.maxTouchPoints > 1) return true;
          return !nav?.userAgent && !!window.matchMedia?.('(pointer: coarse)')?.matches;
        };
        // No extension receives server administration privileges.
        window.__stUserModule.isAdmin = () => false;
        window.__stGroupModule.getGroupNames = () =>
          groupId ? roster.map(member => member.name).filter(Boolean) : [];
        window.__stPersonaModule.getUserAvatar = avatar => {
          if (!personaGrant?.users.has(avatar)) throw new Error('Share the persona from the current panel first');
          // Panel grants carry aliases only. Use the same local icon as the player thumbnail.
          return getThumbnailUrl('persona', avatar);
        };

        function constants(module, fields) {
          for (const [key, value] of Object.entries(fields)) {
            Object.defineProperty(module, key, {
              value: Object.freeze(value), enumerable: true, configurable: true, writable: false
            });
          }
        }
        constants(window.__stAuthorsNoteModule, {
          metadata_keys: {
            prompt: 'note_prompt', interval: 'note_interval', depth: 'note_depth',
            position: 'note_position', role: 'note_role'
          }
        });
        const wi = window.__stWorldInfoModule;
        constants(wi, {
          DEFAULT_DEPTH: newWorldInfoEntryTemplate.depth,
          DEFAULT_WEIGHT: newWorldInfoEntryTemplate.groupWeight,
          ...worldDefaults,
          world_info_insertion_strategy: {evenly:0,character_first:1,global_first:2},
          scan_state: {NONE:0,INITIAL:1,RECURSION:2,MIN_ACTIVATIONS:3},
          SORT_ORDER_KEY:'world_info_sort_order', MAX_SCAN_DEPTH:1000,
          wi_anchor_position: {before: 0, after: 1},
          world_info_position: {before: 0, after: 1, ANTop: 2, ANBottom: 3, atDepth: 4, EMTop: 5, EMBottom: 6, outlet: 7},
          world_info_logic: {AND_ANY: 0, NOT_ALL: 1, NOT_ANY: 2, AND_ALL: 3}
        });
        wi.parseRegexFromString = input => {
          if (typeof input !== 'string' || !input.startsWith('/')) return null;
          const end = input.lastIndexOf('/');
          if (end < 2 || /[^gimsuy]/.test(input.slice(end + 1))) return null;
          for (let i = 1; i < end; i++) {
            if (input[i] === '\\') i++;
            else if (input[i] === '/') return null;
          }
          try { return compileRule({tavern: true, find_regex: input}); }
          catch { return null; }
        };

        class Stopwatch {
          constructor(interval) {
            const ms = Number(interval);
            this.interval = Number.isFinite(ms) && ms > 0 ? ms : 1;
            this.lastAction = Date.now();
          }
          async tick(action) {
            if (Date.now() < this.lastAction + this.interval) return;
            await action();
            this.lastAction = Date.now();
          }
        }

        // cyrb53 uses UTF-16 code units, including both halves of surrogate pairs.
        function getStringHash(text, seed = 0) {
          if (typeof text !== 'string') return 0;
          const mix = (a, b) => Math.imul(0x85ebca6b, a ^ (a >>> 16)) ^ Math.imul(0xc2b2ae35, b ^ (b >>> 13));
          let low = seed ^ 0xdeadbeef;
          let high = seed ^ 0x41c6ce57;
          for (let offset = 0; offset < text.length; offset++) {
            const code = text.charCodeAt(offset);
            low = Math.imul(0x9e3779b1, code ^ low);
            high = Math.imul(0x5f356495, code ^ high);
          }
          low = mix(low, high);
          high = mix(high, low);
          return (low >>> 0) + (high & 0x1fffff) * 2 ** 32;
        }

        // Mirror the filename endpoint locally. Its byte limit applies to one path component.
        async function getSanitizedFilename(name) {
          if (typeof name !== 'string' || !name) throw new TypeError('A filename is required');
          const clean = name.replace(/[\x00-\x1f\x80-\x9f<>:"/\\|?*]/g, '').replace(/[. ]+$/, '');
          if (/^(?:con|prn|aux|nul|com\d|lpt\d)(?:\.|$)/i.test(clean)) return '';
          const bytes = new TextEncoder().encode(clean);
          if (bytes.length <= 255) return clean;
          let end = 255;
          while ((bytes[end] & 0xc0) === 0x80) end--;
          return new TextDecoder('utf-8', {ignoreBOM: true}).decode(bytes.subarray(0, end));
        }

        function isDataURL(value) {
          if (typeof value !== 'string' || !/^data:/i.test(value)) return false;
          const comma = value.indexOf(',');
          if (comma < 0 || /[^a-z0-9!$&'()*+,;=._~:@/?#%\-]/i.test(value.slice(comma + 1))) return false;
          const parts = value.slice(5, comma).split(';');
          const media = parts.shift();
          if (media && !/^[a-z]+\/[a-z0-9.+-]+$/i.test(media)) return false;
          if (parts.length && /^(?:base64)?$/i.test(parts[parts.length - 1])) parts.pop();
          return parts.every(part => /^[a-z-]+=[a-z0-9-]+$/i.test(part));
        }

        async function getBase64Async(file) {
          if (window.FileReader) {
            return new Promise((resolve, reject) => {
              const reader = new window.FileReader();
              reader.onload = () => resolve(reader.result);
              reader.onerror = () => reject(reader.error);
              reader.onabort = () => reject(abortError());
              reader.readAsDataURL(file);
            });
          }
          const bytes = new Uint8Array(await file.arrayBuffer());
          let binary = '';
          for (const byte of bytes) binary += String.fromCharCode(byte);
          return 'data:' + (file.type || 'application/octet-stream') + ';base64,' + btoa(binary);
        }

        function localImage(data) {
          return new Promise((resolve, reject) => {
            if (!isDataURL(data) || !/^data:image\//i.test(data)) throw new TypeError('Expected a local image data URL');
            const image = new window.Image();
            image.onload = () => resolve(image);
            image.onerror = () => reject(new Error('Could not decode the image'));
            image.src = data;
          });
        }
        async function getImageSizeFromDataURL(data) {
          const image = await localImage(data);
          return {width: image.naturalWidth || image.width, height: image.naturalHeight || image.height};
        }
        const imageFormats = new Set(['jpeg', 'png', 'bmp', 'tiff', 'gif', 'apng', 'webp', 'avif']);
        async function ensureImageFormatSupported(file) {
          if (!file.type.startsWith('image/') || imageFormats.has(file.type.slice(6))) return file;
          const image = await localImage(await getBase64Async(file));
          const canvas = document.createElement('canvas');
          canvas.width = image.naturalWidth || image.width;
          canvas.height = image.naturalHeight || image.height;
          const context = canvas.getContext('2d');
          if (!context) throw new Error('Image conversion is unavailable');
          context.fillStyle = 'white';
          context.fillRect(0, 0, canvas.width, canvas.height);
          context.drawImage(image, 0, 0, canvas.width, canvas.height);
          const png = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
          if (!png) throw new Error('PNG encoding failed');
          return new window.File([png], file.name, {type: 'image/png'});
        }
        Object.assign(window.__stUtilsModule, {
          Stopwatch, getStringHash, getSanitizedFilename, isDataURL, getBase64Async,
          getImageSizeFromDataURL, ensureImageFormatSupported
        });
      }
      // Compatibility views over the current page. No server character list,
      // other chats, private card fields or non-selected presets are requested.
      {
        const cardFields=({chid:id=selectedID}={})=>{
          const index=id ?? selectedID;
          const member=/^(0|[1-9]\d*)$/.test(String(index))?rosterMember(Number(index)):null;
          const row=member?.row, active=row && row===cardOwner;
          const expand=value=>typeof value==='string' ? baseChatReplace(value.trim(),currentUserName(),member?.name):'';
          const fields={
            persona:expand(powerUser.persona_description),description:expand(row?.description),
            personality:expand(row?.personality),scenario:expand((active && metadata.scenario) || row?.scenario),
            mesExamples:expand((active && metadata.mes_example) || row?.mes_example),
            firstMessage:expand(row?.first_mes),
            alternateGreetings:Array.isArray(row?.alternate_greetings)?row.alternate_greetings.map(expand):[],
            // The native projection omits author notes, private instructions
            // and extension data. Only a shared chat override can supply system.
            system:active && powerUser.prefer_character_prompt?expand(metadata.system_prompt):'',
            jailbreak:'',version:'',charDepthPrompt:'',creatorNotes:''
          };
          return fields;
        };
        function promptBudget(override) {
          const settings=chatSettings();
          const size=Number(settings.openai_max_context ?? getContext().maxContext);
          const response=Number.isFinite(override) && override>0?override:Number(settings.openai_max_tokens ?? 0);
          if(!Number.isFinite(size) || size<=0 || !Number.isFinite(response) || response<0)
            throw new Error('The current model has no usable context budget');
          return Math.max(0,size-response);
        }
        const expandBias=value=>baseChatReplace(String(value || ''),currentUserName(),currentCharacterName());
        function biases(input,mode) {
          if(mode==='continue' || mode==='impersonate')return {messageBias:'',promptBias:'',isUserPromptBias:false};
          // Parse only the literal quoted bias arguments. Do not execute a
          // template from a chat message or read another member's raw turn.
          const parts=[];
          for(const hit of String(input || '').matchAll(/\{\{\s*bias\s+(?:"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)')\s*\}\}/g))
            parts.push((hit[1] ?? hit[2]).replace(/\\(["'\\])/g,'$1'));
          const direct=parts.length?' '+parts.join(' '):'';
          let previous='';
          if(!input) {
            const rows=getContext().chat || [];
            for(let i=rows.length-(mode==='swipe'?2:1);i>=0;i--) {
              const row=rows[i];
              if(!row || row.hidden || row.is_hidden || !(row.is_user || row.is_system || row.extra?.type==='narrator'))continue;
              if(!row.is_hearing_projection && typeof row.extra?.bias==='string' && row.extra.bias.trim())previous=row.extra.bias;
              break;
            }
          }
          const chosen=direct || previous || powerUser.user_prompt_bias || '';
          return {messageBias:expandBias(direct),promptBias:expandBias(chosen),
            isUserPromptBias:chosen===powerUser.user_prompt_bias};
        }
        function cleanReply(input,impersonate,continuation,incomplete,stops,bias=true,trim=true,wrong=true) {
          const options=dictionary(input)?input:{getMessage:input,isImpersonate:impersonate,isContinue:continuation,
            displayIncompleteSentences:incomplete,stoppingStrings:stops,includeUserPromptBias:bias,
            trimNames:trim,trimWrongNames:wrong};
          let text=String(options.getMessage ?? '');
          if(!text)return '';
          const player=currentUserName(), speaker=currentCharacterName(), playing=!!options.isImpersonate;
          if(options.includeUserPromptBias!==false && !playing && !options.isContinue)
            text=expandBias(powerUser.user_prompt_bias)+text;
          const endings=options.stoppingStrings;
          for(const end of typeof endings==='string'?[endings]:Array.isArray(endings)?endings:[]) {
            if(typeof end!=='string')continue;
            for(let n=Math.min(end.length,text.length);n>0;n--) {
              if(!text.endsWith(end.slice(0,n)))continue;
              text=text.slice(0,-n);
              break;
            }
          }
          text=getRegexedString(text,playing?regexPlacement.USER_INPUT:regexPlacement.AI_OUTPUT);
          if(powerUser.collapse_newlines)text=text.replace(/\n{2,}/g,'\n');
          text=text.replace(/[^\S\r\n]+$/gm,'').split('<|endoftext|>',1)[0];
          const userLabel=!powerUser.allow_name1_display && player?player+':':'';
          const charLabel=!powerUser.allow_name2_display && speaker?speaker+':':'';
          const other=playing?charLabel:userLabel;
          if(other && options.trimWrongNames!==false) {
            if(text.startsWith(other))return '';
            text=text.split('\n'+other,1)[0];
          }
          if(charLabel)text=text.split('\n').map(line=>line.startsWith(charLabel)?
            line.slice(charLabel.length).trimStart():line).join('\n');
          if(playing && options.trimNames!==false && userLabel && text.startsWith(userLabel))
            text=text.slice(userLabel.length).trimStart();
          if(!options.displayIncompleteSentences && powerUser.trim_sentences) {
            const complete=text.match(/^.*[.?!。！？…][”’"')\]]*/s);
            if(complete)text=complete[0];
          }
          return playing || powerUser.trim_spaces?text.trim():text;
        }
        function markdownProcessor() {
          const showdown=resolveLibrary('showdown');
          if(typeof showdown?.Converter!=='function')throw new Error('Showdown is not installed on this page');
          return new showdown.Converter({simpleLineBreaks:true,tables:true,strikethrough:true,emoji:true,
            literalMidWordUnderscores:true,parseImgDimensions:true,underline:true});
        }
        const formatting_stage=Object.freeze({BEFORE_REGEX:'beforeRegex',AFTER_REGEX:'afterRegex',AFTER_MARKDOWN:'afterMarkdown'});
        const hook_order=Object.freeze({EARLIEST:0,EARLY:10,NORMAL:50,LATE:90,LATEST:100});
        const formattingHooks=new Map(Object.values(formatting_stage).map(key=>[key,[]]));
        const messageFormatter={
          stage:formatting_stage,order:hook_order,format:formattedMessage,
          addHook(fn,{stage=formatting_stage.AFTER_MARKDOWN,order=hook_order.NORMAL}={}) {
            if(typeof fn!=='function' || fn.constructor?.name==='AsyncFunction')
              throw new TypeError('Formatting requires a synchronous callback');
            const list=formattingHooks.get(stage);
            if(!list)throw new RangeError('Unknown formatting stage');
            list.push({fn,order});
            list.sort((a,b)=>a.order-b.order);
          },
          runStage(stage,value,base) {
            const list=formattingHooks.get(stage);
            if(!list?.length)return value;
            const ctx=Object.freeze({...base,stage});
            for(const {fn} of list.slice()) {
              try {
                const next=fn(value,ctx);
                if(typeof next==='string')value=next;
                else if(next?.then)Promise.resolve(next).catch(()=>report('messageFormatting','host'));
              } catch {report('messageFormatting','host');}
            }
            return value;
          }
        };
        window.__stFormatterModule={MessageFormatter:messageFormatter,formatting_stage,hook_order};
        contextExtras.messageFormatter=messageFormatter;
        function formattedMessage(input,name,system,user,id,_overrides,reasoning=false) {
          if(!input)return '';
          const rows=getContext().chat || [], index=Number(id);
          const base={ch_name:name,isSystem:system,isUser:user,messageId:id,isReasoning:reasoning};
          let text=String(input);
          if(!system) {
            if(index===0 && !user && !reasoning)text=baseChatReplace(text,currentUserName(),name);
            if(!user && name && !powerUser.show_user_prompt_bias && powerUser.user_prompt_bias) {
              const prefix=expandBias(powerUser.user_prompt_bias);
              if(text.startsWith(prefix))text=text.slice(prefix.length);
            }
            const role=reasoning?regexPlacement.REASONING:user?regexPlacement.USER_INPUT:
              rows[index]?.extra?.type==='narrator'?regexPlacement.SLASH_COMMAND:regexPlacement.AI_OUTPUT;
            let depth;
            if(rows[index] && !rows[index].is_system) {
              depth=0;
              for(let i=index+1;i<rows.length;i++)if(!rows[i]?.is_system)depth++;
            }
            text=messageFormatter.runStage(formatting_stage.BEFORE_REGEX,text,base);
            text=getRegexedString(text,role,{isMarkdown:true,depth,characterOverride:name});
            text=messageFormatter.runStage(formatting_stage.AFTER_REGEX,text,base);
          }
          // Keep the same HTML policy as the resident card renderer. An
          // extension cannot override the sanitizer from this compatibility API.
          const purifier=resolveLibrary('DOMPurify');
          if(typeof purifier?.sanitize==='function' && typeof resolveLibrary('showdown')?.Converter==='function') {
            const html=markdownProcessor().makeHtml(text);
            return String(purifier.sanitize(messageFormatter.runStage(formatting_stage.AFTER_MARKDOWN,html,base)));
          }
          const fallback=messageFormatter.runStage(formatting_stage.AFTER_MARKDOWN,text,base);
          return htmlEscape(fallback).replace(/\r\n?|\n/g,'<br>');
        }
        const projectedManager=(api='openai')=>({...getPresetManager(),getPresetList(requested=api) {
          const name=getLoadedPresetName();
          if(requested!=='openai' || !name)return {presets:[],preset_names:{},settings:{}};
          const settings=copy(chatSettings());
          const presets=[copy(settings)];
          const preset_names={[name]:0};
          if(Array.isArray(config.catalog?.presetNames)) {
            for(const extra of config.catalog.presetNames) {
              if(typeof extra==='string' && extra && !Object.hasOwn(preset_names,extra)) {
                preset_names[extra]=presets.length;
                presets.push({name:extra});
              }
            }
          }
          return {presets,preset_names,settings};
        }});
        const systemTypes='help welcome empty generic narrator comment slash_commands formatting hotkeys macros welcome_prompt assistant_note assistant_message'.split(' ');
        const redraw=rows=>{
          if(typeof window.__yjSyncChatDOM!=='function' || !document.getElementById?.('chat'))
            throw new Error('This page has no projected transcript');
          window.__yjSyncChatDOM(rows);
        };
        let pendingScroll=null;
        const additions={
          MAX_INJECTION_DEPTH:10000,
          system_message_types:Object.fromEntries(systemTypes.map(value=>[value.toUpperCase(),value])),
          system_avatar:avatarBadge('#e1e8f1','#486682'),
          getPresetManager:projectedManager,
          getCharacterCardFields:cardFields,
          async getCharacters() {
            // Reading the roster does not change the native speaker or grant
            // permissions for another card. Preserve the page's live bindings.
            return roster.map((_,i)=>{
              const current=rosterMember(i);
              if(!current)throw new Error('The projected character roster changed');
              const row=current.row;
              const fields={name:current.name};
              if(row===cardOwner) {
                for(const key of ['description','personality','scenario','mes_example','first_mes','alternate_greetings','tags'])
                  if(own(row,key))fields[key]=copy(row[key]);
              }
              const data=copy(fields);
              if(row===cardOwner && catalog.character[0])data.extensions={world:catalog.character[0]};
              return {...fields,avatar:current.avatar,chat:config.session,speaker:row===cardOwner,data};
            });
          },
          getExtensionPromptRoleByName(role) {
            if(Object.values(promptRoles).includes(role))return role;
            return role==='user'?promptRoles.USER:role==='assistant'?promptRoles.ASSISTANT:promptRoles.SYSTEM;
          },
          getMaxContextSize:promptBudget,getMaxPromptTokens:promptBudget,
          countOccurrences(value,pattern) {
            const text=String(value), part=String(pattern);
            if(!part.length)return text.length;
            let count=0, offset=0;
            while((offset=text.indexOf(part,offset))!==-1){count++;offset++;}
            return count;
          },
          isOdd:value=>value%2!==0,
          getBiasStrings:biases,cleanUpMessage:cleanReply,messageFormatting:formattedMessage,
          reloadMarkdownProcessor:markdownProcessor,
          async clearChat({clearData=false}={}) {
            if(clearData)throw new Error('Clearing saved messages requires the native theater');
            redraw([]);
          },
          async printMessages(){redraw(getContext().chat || []);},
          async redisplayChat({targetChat=getContext().chat,startIndex=0}={}) {
            if (!Array.isArray(targetChat) || !Number.isSafeInteger(startIndex) || startIndex<0)
              throw new TypeError('Expected a transcript and a valid starting index');
            const live=getContext().chat || [];
            redraw(startIndex && targetChat!==live
              ?live.slice(0,startIndex).concat(targetChat.slice(startIndex)):targetChat);
          },
          scrollChatToBottom({waitForFrame=false}={}) {
            if(powerUser.auto_scroll_chat_to_bottom===false)return;
            const chat=document.getElementById?.('chat');
            if(!chat)throw new Error('This page has no projected transcript');
            if(pendingScroll!=null)window.cancelAnimationFrame?.(pendingScroll);
            const scroll=()=>{pendingScroll=null;chat.scrollTop=chat.scrollHeight;};
            if(waitForFrame && typeof window.requestAnimationFrame==='function')pendingScroll=window.requestAnimationFrame(scroll);
            else scroll();
          },
          setGenerationProgress(progress) {
            const field=document.getElementById?.('send_textarea');
            if(!field?.style)throw new Error('No extension composer on this page');
            const value=Number(progress ?? 0);
            if(!Number.isFinite(value))throw new TypeError('Invalid generation progress');
            field.style.background=value?'linear-gradient(90deg,rgba(45,137,93,.75) '+Math.max(0,Math.min(100,value))+'%,transparent 0)':'';
            field.style.transition=value?'background .25s ease':'';
          }
        };
        Object.assign(scriptAPI,additions);
        Object.assign(window.__stScriptModule,additions);
        for(const target of [window.__stPresetModule,sharedAPI,helper,window])target.getPresetManager=projectedManager;
        promptFacade.renderDebounced=window.__stUtilsModule.debounce((...args)=>{
          promptFacade.render(...args).catch(()=>report('prompt','host'));
        },1000);
      }
      // Utilities are scoped to this page, just like the live extension registry.
      {
        class SimpleMutex {
          constructor(callback) {this.callback=callback;this.isBusy=false;}
          async update(...args) {
            if (this.isBusy) return;
            this.isBusy=true;
            try {await this.callback(...args);}
            finally {this.isBusy=false;}
          }
        }
        function humanizedDateTime(timestamp=Date.now()) {
          const d=new Date(timestamp), num=(value,width=2)=>String(value).padStart(width,'0');
          return [d.getFullYear(),num(d.getMonth()+1),num(d.getDate())].join('-')+'@'+
            num(d.getHours())+'h'+num(d.getMinutes())+'m'+num(d.getSeconds())+'s'+num(d.getMilliseconds(),3)+'ms';
        }
        function timestampToMoment(input) {
          const moment=resolveLibrary('moment');
          if(typeof moment!=='function')throw new Error('Moment unavailable');
          let value;
          if(Object.prototype.toString.call(input)==='[object Date]')value=moment(input);
          else if(typeof input==='number' || /^\d+$/.test(input))
            value=Number(input)>=0 ? moment(Number(input)) : moment.invalid();
          else if(typeof input==='string') {
            const match=input.match(/(\d{4})-(\d\d?)-(\d\d?)\s*@(\d\d?)h\s*(\d\d?)m\s*(\d\d?)s(?:\s*(\d{1,3})ms)?/);
            if(match) {
              const [,year,month,day,hours,minutes,seconds,ms='0']=match;
              value=moment.utc([+year,month-1,+day,+hours,+minutes,+seconds,+ms]).local();
            } else {
              value=moment(input,moment.ISO_8601,true);
              if(!value.isValid() && /^[a-z]+ \d{1,2}, \d{4} \d{1,2}:\d{1,2}\s*[ap]m$/i.test(input))
                value=moment(input,['MMMM D, YYYY h:mma','MMM D, YYYY h:mma'],'en');
            }
          }
          return (value || moment.invalid()).locale(getCurrentLocale());
        }
        function registerHelper(...args) {
          const handlebars=resolveLibrary('Handlebars');
          if(typeof handlebars?.registerHelper!=='function')throw new Error('Handlebars unavailable');
          return handlebars.registerHelper(...args);
        }
        function getExtensionManifest(name) {
          const normalized=extensionName(name);
          if(!normalized)return null;
          const same=alias=>alias.localeCompare(normalized,undefined,{sensitivity:'base'})===0;
          const row=installed.get(normalized) || items.find(item=>item.manifest && aliases(item).some(same));
          return row?.manifest ? copy(row.manifest) : null;
        }
        let menuPending=false, retired=false;
        window.addEventListener?.('pagehide',event=>{if(!event?.persisted)retired=true;});
        async function openThirdPartyExtensionMenu(suggestUrl='') {
          if(retired || !panelPresented || config.manual || !config.session || readOnlyHistory || menuPending)
            throw new Error('Open the active story extension panel to install an extension');
          menuPending=true;
          try {
            const result=await call({type:'openThirdPartyExtensionMenu',session:config.session,url:String(suggestUrl ?? '').trim()});
            if(retired)throw new Error('Extension panel closed');
            return result;
          } finally {menuPending=false;}
        }
        window.__stMutexModule={SimpleMutex};
        Object.assign(window.__stExtensionsModule,{ModuleWorkerWrapper:SimpleMutex,getExtensionManifest,openThirdPartyExtensionMenu});
        Object.assign(window.__stUtilsModule,{timestampToMoment});
        Object.assign(window.__stTimeModule,{humanizedDateTime});
        Object.assign(contextExtras,{...window.__stI18nModule,isMobile:window.__stTimeModule.isMobile,
          ModuleWorkerWrapper:SimpleMutex,humanizedDateTime,timestampToMoment,uuidv4:freshUUID,registerHelper,
          getExtensionManifest,openThirdPartyExtensionMenu,symbols:{ignore:window.__stConstantsModule.IGNORE_SYMBOL},
          constants:{unset:UNSET_VALUE}});
      }
      // ToolManager only sees handlers registered in this document. Native
      // tools remain on the approved request path and are never callable here.
      {
        const argsOf=value=>typeof value==='string'?JSON.parse(value || '{}'):value ?? {};
        const serialized=value=>typeof value==='string'?value:JSON.stringify(value);
        const supported=toolAPI.isToolCallingSupported;
        const allowed=(type,settings)=>supported(settings) && !['impersonate','quiet','continue'].includes(type);
        const toFunction=(name,tool)=>({type:'function',function:{name,description:String(tool.description || name),
          parameters:copy(schema(tool.parameters))}});
        const currentTool=(name,tool)=>!!tool && supported() && !ambiguousTools.has(name) && tools.get(name)===tool;
        async function callable(name,tool) {
          if(!currentTool(name,tool))return false;
          if(typeof tool.shouldRegister==='function' && !await tool.shouldRegister())return false;
          return currentTool(name,tool);
        }
        function callsIn(data,check) {
          const message=data?.choices?.find(item=>(item?.index ?? 0)===0)?.message ?? data?.message;
          let rows=Array.isArray(data)?(Array.isArray(data[0])?data[0]:data):message?.tool_calls ?? data?.tool_calls;
          const old=message?.function_call ?? data?.function_call;
          const explicit=!!rows || old!=null;
          if(old!=null) {
            if(rows!=null && check)check.invalid=true;
            else rows=[{function:old}];
          }
          if(!rows)rows=data?.responseContent?.parts ?? data?.content;
          if(!rows)return [];
          const result=[];
          for(let row of Array.isArray(rows)?rows:[rows]) {
            if(!row){if(check && explicit)check.invalid=true;continue;}
            if(row.tool_calls) {result.push(...callsIn(row.tool_calls,check));continue;}
            const call=row.functionCall ?? row;
            if(call.name && (call.type==='tool_use' || own(call,'args') || own(call,'input')))
              row={id:call.id || freshUUID(),function:{name:call.name,arguments:call.input ?? call.args},
                signature:row.thoughtSignature || row.signature};
            if(!row.function?.name) {
              if(check && (explicit || row.functionCall || row.type==='tool_use'))check.invalid=true;
              continue;
            }
            const reason=message?.reasoning_details?.find(r=>r.id===row.id && r.type==='reasoning.encrypted');
            result.push(reason?{...row,signature:reason.data}:row);
          }
          return result;
        }
        class ToolManager {
          static get RECURSE_LIMIT(){return 5;}
          static get tools(){
            return Array.from(tools,([name,tool])=>({name,displayName:tool.displayName || name,
              stealth:!!tool.stealth,toFunctionOpenAI:()=>toFunction(name,tool),
              shouldRegister:async()=>typeof tool.shouldRegister!=='function' || !!await tool.shouldRegister(),
              invoke:async args=>{if(!await callable(name,tool))throw new Error('Tool disabled');
                return tool.action(checkedToolArgs(tool,argsOf(args)));},
              formatMessage:args=>ToolManager.formatToolCallMessage(name,args)}));
          }
          static registerFunctionTool(...args){return registerFunctionTool(...args);}
          static unregisterFunctionTool(name){return unregisterFunctionTool(name);}
          static isToolCallingSupported(settings,model){return supported(settings,model);}
          static canPerformToolCalls(type,settings,model){return allowed(type,settings,model);}
          static isStealthTool(name){return !!tools.get(name)?.stealth;}
          static getDisplayName(name){return tools.get(name)?.displayName || name;}
          static async formatToolCallMessage(name,args) {
            try {
              const tool=tools.get(name);
              if(typeof tool?.formatMessage==='function')return await tool.formatMessage(argsOf(args));
            } catch {}
            return ToolManager.getDisplayName(name);
          }
          static async registerFunctionToolsOpenAI(data) {
            if(!supported() || data.tool_choice==='none' || data.function_call==='none')return;
            const legacy=data.functions!=null || data.function_call!=null;
            if(legacy && (data.tools!=null || data.tool_choice!=null))throw new Error('Mixed tool protocols');
            const key=legacy?'functions':'tools', choice=legacy?'function_call':'tool_choice';
            if(data[key]!=null && !Array.isArray(data[key]))throw new Error('Invalid tool declarations');
            const list=[...(data[key] || [])];
            const offered=new Set(list.map(item=>item?.function?.name ?? item?.name));
            for(const [name,tool] of tools) {
              if(offered.has(name) || !await callable(name,tool))continue;
              const entry=toFunction(name,tool);
              list.push(legacy?entry.function:entry);
              offered.add(name);
            }
            if(list.length){data[key]=list;data[choice]??='auto';}
          }
          static async invokeFunctionTool(name,parameters) {
            try {
              const tool=tools.get(name);
              if(!await callable(name,tool))throw new Error('Tool unavailable');
              const args=checkedToolArgs(tool,argsOf(parameters));
              return serialized(await tool.action(args));
            } catch(error) {
              return new Error(error?.message || 'Tool failed',{cause:name});
            }
          }
          static hasToolCalls(data){return callsIn(data).length>0;}
          static async invokeFunctionTools(data,{reasoningText=null}={}) {
            const invocations=[],stealthCalls=[],errors=[];
            const check={invalid:false}, batch=callsIn(data,check), ids=new Set(), live=new Map(), prepared=new Map();
            if(check.invalid)errors.push(new Error('Malformed tool call'));
            let rejected=check.invalid;
            for(const call of batch) {
              const name=call.function.name, tool=tools.get(name);
              if(!currentTool(name,tool) || (call.id && ids.has(call.id))) {rejected=true;break;}
              if(call.id)ids.add(call.id);
              try {
                prepared.set(call,checkedToolArgs(tool,copy(argsOf(call.function.arguments))));
                if(!live.has(name) && !await callable(name,tool)){rejected=true;break;}
                live.set(name,tool);
              } catch {rejected=true;break;}
            }
            if([...live].some(([name,tool])=>!currentTool(name,tool)))rejected=true;
            for(const call of batch) {
              const {name,arguments:args}=call.function;
              const tool=live.get(name);
              let result;
              try {
                if(rejected || !currentTool(name,tool))throw new Error('Tool batch unavailable');
                result=serialized(await tool.action(prepared.get(call)));
              } catch(error) {
                rejected=true;
                result=new Error(error?.message || 'Tool failed',{cause:name});
              }
              const error=result instanceof Error;
              if(error)errors.push(result);
              if(ToolManager.isStealthTool(name)){stealthCalls.push(name);continue;}
              invocations.push({id:call.id,displayName:ToolManager.getDisplayName(name),name,parameters:serialized(args),
                result:error?String(result):result,error,signature:call.signature || null,reasoning:reasoningText || null});
            }
            return {invocations,stealthCalls,errors};
          }
          static async saveFunctionToolInvocations(invocations) {
            if(!Array.isArray(invocations) || !invocations.length)return;
            const summary=invocations.map(row=>row.displayName || row.name).join('、');
            await contextExtras.sendSystemMessage('tool',summary,{isSmallSys:true,tool_invocations:copy(invocations)});
            for(const type of ['TOOL_CALLS_PERFORMED','TOOL_CALLS_RENDERED'])
              if(types[type])await events.emit(types[type],invocations);
          }
          static showToolCallError(errors) {
            if(errors?.length)window.toastr?.error?.('工具调用失败',String(errors.length));
          }
          static parseToolCalls(target,data,signatures={}) {
            if(!supported())return;
            const merge=(choice,index,delta)=>{
              if(!Number.isSafeInteger(choice) || !Number.isSafeInteger(index) || choice<0 || index<0 || !delta)return;
              const list=target[choice] ??= [];
              const row=list[index] ??= {};
              if(delta.id)row.id=delta.id;
              if(delta.type)row.type=delta.type;
              if(delta.function) {
                const fn=row.function ??= {};
                for(const field of ['name','arguments']) {
                  const part=delta.function[field];
                  if(part!=null)fn[field]=(fn[field] || '')+serialized(part);
                }
              }
              if(row.id && own(signatures,row.id))row.signature=signatures[row.id];
              if(delta.signature)row.signature=delta.signature;
            };
            for(const [ci,choice] of (data?.choices || []).entries())
              for(const [i,delta] of (choice?.delta?.tool_calls || []).entries())
                merge(choice.index ?? ci,delta?.index>=0?delta.index:i,delta);
            const block=data?.content_block, index=data?.index ?? 0;
            if(block?.type==='tool_use')
              merge(0,index,{id:block.id,type:'function',function:{name:block.name,
                arguments:Object.keys(block.input || {}).length?block.input:''}});
            if(data?.delta?.partial_json!=null)merge(0,index,{function:{arguments:data.delta.partial_json}});
            if(data?.delta?.message?.tool_calls) {
              const calls=data.delta.message.tool_calls;
              for(const [i,entry] of (Array.isArray(calls)?calls:[calls]).entries())merge(0,entry.index ?? index+i,entry);
            }
            for(const [i,part] of (data?.responseContent?.parts || []).entries()) {
              const call=part.functionCall;
              if(call)merge(0,i,{id:call.id || freshUUID(),type:'function',signature:part.thoughtSignature,
                function:{name:call.name,arguments:call.args}});
            }
          }
        }
        Object.assign(contextExtras,{ToolManager,canPerformToolCalls:allowed});
        Object.assign(window.__stToolsModule,{ToolManager,canPerformToolCalls:allowed});
      }
      {
        const el=(tag,klass='',text)=>{
          const node=document.createElement(tag);
          node.className=klass;
          if(text!=null)node.textContent=String(text);
          return node;
        };
        function fill(target,content) {
          const node=content?.jquery?content[0]:content;
          if(node?.nodeType){target.append(node);return;}
          const purifier=resolveLibrary('DOMPurify');
          if(purifier?.sanitize)target.innerHTML=String(purifier.sanitize(String(content ?? '')));
          else target.textContent=String(content ?? '');
        }
        function styleDialogs() {
          if(document.getElementById('yj-extension-dialog-styles'))return;
          const css=el('style');
          css.id='yj-extension-dialog-styles';
          css.textContent=[
            '.yj-modal{box-sizing:border-box;margin:auto;max-height:84vh;max-height:84dvh;width:min(92vw,34rem);padding:1rem;',
            'border:none;border-radius:1.125rem;background:Canvas;color:CanvasText;overflow:auto;overscroll-behavior:contain;',
            'box-shadow:0 1rem 4rem #0003;font:inherit;overflow-wrap:anywhere}',
            '.yj-modal::backdrop{background:#10152677}.yj-modal .popup-content{overflow:auto;min-width:0}',
            '.yj-modal textarea,.yj-modal input:not([type=checkbox]){font-size:max(1em,16px);width:100%;box-sizing:border-box}',
            '.yj-modal label{display:block;padding:.5em 0}.yj-modal button,.yj-loading button{min-height:44px;min-width:44px;',
            'font:inherit;border:none;border-radius:.75rem;padding:.4em .8em;color:inherit;background:#80809024}',
            '.yj-modal .popup-button-ok{background:#5853ba;color:white}.yj-modal .popup-controls{display:flex;gap:.5em;',
            'flex-wrap:wrap;justify-content:flex-end;margin-top:1em}.yj-modal .popup-close{float:right}',
            '.yj-loading{display:flex;gap:.7em;align-items:center;justify-content:center}',
            '.yj-toast{position:fixed;bottom:max(1em,env(safe-area-inset-bottom));left:4vw;max-width:92vw;z-index:2147483646;',
            'border-radius:1em;padding:.55em .85em;background:#282642;color:white;box-sizing:border-box;overflow-wrap:anywhere}',
            '.yj-loading::before{content:"";flex-shrink:0;width:1em;height:1em;border-radius:50%;border:2px solid #8886;',
            'border-top-color:currentColor}@keyframes yj-wait{to{transform:rotate(360deg)}}',
            '@media(prefers-reduced-motion:no-preference){.yj-loading::before{animation:yj-wait .85s linear infinite}}'
          ].join('');
          (document.head || document.body).append(css);
        }
        const popupKind=type=>popupTypes[String(type).toUpperCase()] ?? Number(type ?? popupTypes.TEXT);
        const popups=[];
        const topLayer=()=>popups.at(-1)?.dlg || document.body;
        class Popup {
          constructor(content,type=popupTypes.TEXT,inputValue='',options={}) {
            this.id=freshUUID();
            this.type=popupKind(type);
            this.inputValue=inputValue;
            this.options=options ?? {};
            this.source=content;
            this.customButtons=this.options.customButtons;
            this.customInputs=this.options.customInputs;
            this.onOpen=this.options.onOpen;
            this.onClosing=this.options.onClosing;
            this.onClose=this.options.onClose;
            this.controls=new Map();
            this.dismiss=()=>this.finish(null,null,true);
            if(window.document?.createElement && window.document?.body?.append)this.build();
          }
          build() {
            const opts=this.options;
            const dlg=this.dlg=el('dialog','popup yj-modal');
            dlg.dataset.id=this.id;
            if(opts.wide || opts.large)dlg.style.width='min(94vw,58rem)';
            if(opts.transparent)dlg.style.background='transparent';
            this.body=el('div','popup-body');
            this.content=el('div','popup-content');
            fill(this.content,this.source);
            this.mainInput=el('textarea','popup-input');
            this.mainInput.value=String(this.inputValue ?? '');
            this.mainInput.rows=Number(opts.rows)>0?Number(opts.rows):3;
            this.mainInput.hidden=this.type!==popupTypes.INPUT;
            this.mainInput.setAttribute('aria-label',opts.title || '输入内容');
            this.inputControls=el('div','popup-inputs');
            this.buttonControls=el('div','popup-controls');
            const close=el('button','popup-close','×');
            close.type='button';
            close.setAttribute('aria-label','关闭弹窗');
            close.addEventListener('click',()=>this.completeCancelled());
            dlg.addEventListener('cancel',event=>{event.preventDefault();this.completeCancelled();});
            dlg.addEventListener('close',()=>{if(!this.finished)this.dismiss();});
            this.body.append(close);
            if(opts.title)this.body.append(el('h3','popup-title',opts.title));
            dlg.setAttribute('aria-label',opts.title || '扩展交互弹窗');
            this.body.append(this.content,this.mainInput,this.inputControls,this.buttonControls);
            dlg.append(this.body);
            for(const input of this.customInputs || []) {
              if(!input?.id || this.controls.has(input.id))continue;
              const label=el('label'),field=el(input.type==='textarea'?'textarea':'input');
              field.id=String(input.id);label.htmlFor=field.id;
              if(field.tagName==='INPUT')field.type=['text','number'].includes(input.type)?input.type:'checkbox';
              field.disabled=!!input.disabled;field.autofocus=!!input.autoFocus;
              if(field.type==='checkbox')field.checked=!!input.defaultState;
              else field.value=String(input.defaultValue ?? input.value ?? '');
              for(const key of ['min','max','step','placeholder','rows'])
                if(input[key]!=null)field.setAttribute(key,String(input[key]));
              if(input.tooltip)label.title=String(input.tooltip);
              label.append(el('span','',input.label),field);
              this.controls.set(input.id,field);
              this.inputControls.append(label);
            }
            const add=(name,text,result,desc={})=>{
              const button=el('button','menu_button popup-button-'+name+' result-control',text);
              button.type='button';
              button.dataset.result=String(result);
              if(desc.classes?.length)button.classList.add(...desc.classes);
              if(desc.tooltip)button.title=String(desc.tooltip);
              button.addEventListener('click',async event=>{
                try {
                  if(typeof desc.action==='function')await desc.action.call(button,event);
                  if(result!=='staging' && !event.defaultPrevented)await this.complete(result);
                } catch {report('popup','host');}
              });
              this.buttonControls.append(button);
              return button;
            };
            for(const [index,item] of (this.customButtons || []).entries()) {
              const desc=typeof item==='string'?{text:item,result:index+2}:item;
              add('custom',desc.text,own(desc,'result')?desc.result:'staging',desc);
            }
            if(opts.cancelButton ?? [popupTypes.CONFIRM,popupTypes.INPUT,popupTypes.CROP].includes(this.type))
              this.cancelButton=add('cancel',typeof opts.cancelButton==='string'?opts.cancelButton:'取消',0);
            if(opts.okButton ?? this.type!==popupTypes.DISPLAY)
              this.okButton=add('ok',typeof opts.okButton==='string'?opts.okButton:'确定',1);
          }
          setAutoFocus({applyAutoFocus=true}={}) {
            if(!applyAutoFocus)return;
            const target=this.dlg?.querySelector('[autofocus]') || (!this.mainInput?.hidden && this.mainInput)
              || this.okButton || this.cancelButton;
            target?.focus?.({preventScroll:true});
          }
          show() {
            if(this.pending)return this.pending;
            this.pending=new Promise((resolve,reject)=>{this.resolve=resolve;this.reject=reject;});
            onPanelDismiss.add(this.dismiss);
            this.present().catch(error=>{this.teardown();this.reject(error);});
            return this.pending;
          }
          async present() {
            if(!panelPresented || !this.dlg?.showModal) {
              if(typeof helper.callGenericPopup!=='function' || this.type===popupTypes.CROP ||
                this.customInputs?.length || this.customButtons?.length || this.source?.nodeType || this.source?.jquery)
                throw new Error('Open the extension panel for an interactive dialog');
              let result;
              do {
                result=await helper.callGenericPopup(this.source,this.type,this.inputValue,this.options);
                if(this.finished)return;
                if(this.type===popupTypes.INPUT && typeof result==='string') {
                  if(this.mainInput)this.mainInput.value=result;
                  this.inputValue=result;
                  result=1;
                }
                await this.complete(result===true?1:result===false?0:result);
              } while(!this.finished);
              return;
            }
            styleDialogs();
            document.body.append(this.dlg);
            this.dlg.showModal();
            popups.push(this);
            if(this.type===popupTypes.CROP) {
              if(!this.options.cropImage || !window.Cropper)throw new Error('Choose an image to crop');
              this.cropImage=el('img','popup-crop-image');
              this.cropImage.style.maxWidth='100%';
              this.cropImage.src=this.options.cropImage;
              this.content.append(this.cropImage);
              this.cropper=new window.Cropper(this.cropImage,{aspectRatio:this.options.cropAspect ?? 2/3,
                crop:event=>{this.cropData=event.detail;},checkCrossOrigin:false});
            }
            this.setAutoFocus({applyAutoFocus:this.options.autoFocus!==false});
            await this.onOpen?.(this);
          }
          async complete(result) {
            if(this.finished || this.closing || !this.pending)return;
            this.closing=true;
            try {
              this.result=result;
              this.value=result;
              if(this.type===popupTypes.INPUT)
                this.value=result==null?null:result>=1?this.mainInput?.value ?? this.inputValue:false;
              if(this.type===popupTypes.CROP) {
                const canvas=result>=1?this.cropper?.getCroppedCanvas():null;
                if(result>=1 && !canvas)return;
                this.value=canvas?canvas.toDataURL('image/jpeg'):null;
              }
              if(this.controls.size)this.inputResults=new Map(Array.from(this.controls,([id,field])=>
                [id,field.type==='checkbox'?field.checked:field.value]));
              if(this.onClosing && !await this.onClosing(this)) {
                this.result=this.value=this.inputResults=undefined;
                return;
              }
              return await this.finish(this.value,result,false);
            } catch(error){this.teardown();this.reject(error);}
            finally {this.closing=false;}
          }
          completeAffirmative(){return this.complete(1);}
          completeNegative(){return this.complete(0);}
          completeCancelled(){return this.complete(null);}
          teardown() {
            this.finished=true;
            onPanelDismiss.delete(this.dismiss);
            if(popups.includes(this))popups.splice(popups.indexOf(this),1);
            this.cropper?.destroy();
            if(this.dlg?.open)this.dlg.close();
            this.dlg?.remove?.();
          }
          async finish(value,result,retired) {
            if(this.finished)return;
            this.teardown();
            this.value=value;
            this.result=result;
            if(!retired) {
              Popup.util.lastResult={value,result,inputResults:this.inputResults};
              try {await this.onClose?.(this);} catch {report('popup','host');}
            }
            this.resolve(value);
            return value;
          }
        }
        function callGenericPopup(content,type,inputValue,options) {
          return new Popup(content,type,inputValue,options).show();
        }
        const buildText=(header,text)=>'<h3>'+htmlEscape(header)+'</h3>'+(text ?? '');
        Popup.util={popups,lastResult:null,isPopupOpen:()=>popups.length>0,getTopmostModalLayer:topLayer};
        Popup.show={
          confirm:(header,text,opts)=>callGenericPopup(buildText(header,text),popupTypes.CONFIRM,'',opts),
          text:(header,text,opts)=>callGenericPopup(buildText(header,text),popupTypes.TEXT,'',opts),
          async input(header,text,value='',opts) {
            const answer=await callGenericPopup(buildText(header,text),popupTypes.INPUT,value,opts);
            return typeof answer==='string'?answer:null;
          }
        };
        Object.assign(window.__stPopupModule,{Popup,callGenericPopup,PopupUtils:{BuildTextWithHeader:buildText},
          getTopmostModalLayer:topLayer});
        Object.assign(contextExtras,{Popup,callGenericPopup,POPUP_TYPE:popupTypes,POPUP_RESULT:popupResults});
        Object.assign(window,{Popup,POPUP_TYPE:popupTypes,POPUP_RESULT:popupResults,callGenericPopup});
        const handles=new Map();
        const modes=Object.freeze({NONE:'none',STATIC:'static',STOPPABLE:'stoppable'});
        function overlay() {
          const root=el('div','yj-loading');
          root.setAttribute('role','status');
          root.setAttribute('aria-live','polite');
          return root;
        }
        class ActionLoaderHandle {
          constructor({blocking=true,toastMode=modes.STOPPABLE,slug=null,message='正在生成…',title='',
            stopTooltip='停止',overlayContent=null,onStop=null,onHide=null,predisposed=false}={}) {
            this.id=freshUUID();this.slug=slug;this.blocking=!!blocking;this.onStop=onStop;this.onHide=onHide;
            if(predisposed)return;
            this.dispose=()=>{
              handles.delete(this.id);
              onPanelDismiss.delete(this.dispose);
              if(this.node?.open)this.node.close();
              this.node?.remove();
            };
            if(window.document?.body?.append && (blocking || toastMode!==modes.NONE || overlayContent)) {
              styleDialogs();
              const container=this.node=el(blocking?'dialog':'div',blocking?'yj-modal':'yj-toast');
              const body=overlay();
              container.append(body);
              if(overlayContent)fill(body,overlayContent);
              else body.append(el('span','',[title,message].filter(Boolean).join(' · ')));
              const stoppable=toastMode===modes.STOPPABLE;
              if(stoppable) {
                const stop=el('button','',stopTooltip);
                stop.type='button';
                stop.addEventListener('click',()=>this.stop());
                body.append(stop);
              }
              container.addEventListener('cancel',event=>{event.preventDefault();if(stoppable)this.stop();});
              topLayer().append(container);
              if(blocking)container.showModal?.();
            }
            handles.set(this.id,this);
            onPanelDismiss.add(this.dispose);
          }
          get isActive(){return handles.get(this.id)===this;}
          get isBlocking(){return this.blocking && this.isActive;}
          async complete(stop) {
            if(!this.isActive || this.pending)return this.pending;
            this.pending=Promise.resolve().then(async()=>{
              if(!this.isActive)return;
              try {
                if(stop)await (this.onStop || stopGeneration)();
                else await this.onHide?.();
              } catch {report('loader','host');}
              finally {this.dispose();}
            });
            return this.pending;
          }
          stop(){return this.complete(true);}
          hide(){return this.complete(false);}
        }
        const loader={
          ToastMode:modes,Handle:ActionLoaderHandle,createOverlay:overlay,
          show:options=>new ActionLoaderHandle(options),get:id=>handles.get(id),active:()=>[...handles.values()],
          isBlocking:()=>[...handles.values()].some(item=>item.isBlocking),
          async hide(handle=null) {
            const selected=handle==null?loader.active():handle instanceof ActionLoaderHandle && handle.isActive?[handle]:[];
            await Promise.all(selected.map(item=>item.hide()));
            return selected.length>0;
          }
        };
        let legacy;
        function showLoader() {
          if(!legacy?.isActive)legacy=loader.show({message:'加载中…',toastMode:modes.NONE});
        }
        async function hideLoader(){const last=legacy;legacy=null;if(last)await last.hide();}
        Object.assign(contextExtras,{loader,showLoader,hideLoader});
        window.__stLoaderModule={showLoader,hideLoader};
        window.__stActionLoaderModule={loader,ActionLoaderHandle,ActionLoaderToastMode:modes,showActionLoader:loader.show,
          hideActionLoader:loader.hide,getActiveLoaderHandles:loader.active,getLoaderHandleById:loader.get,
          createDefaultLoaderOverlay:loader.createOverlay};
      }
      const hosts={
        'script.js':window.__stScriptModule,
        'lib.js':window.__stLibModule,
        'lib/eventemitter.js':{EventEmitter},
        'scripts/extensions.js':window.__stExtensionsModule,
        'scripts/st-context.js':window.__stContextModule,
        'scripts/events.js':window.__stScriptModule,
        'scripts/openai.js':window.__stOpenAIModule,
        'scripts/world-info.js':window.__stWorldInfoModule,
        'scripts/user.js':window.__stUserModule,
        'scripts/chats.js':window.__stChatsModule,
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
        'scripts/message-formatter.js':window.__stFormatterModule,
        'scripts/loader.js':window.__stLoaderModule,
        'scripts/action-loader.js':window.__stActionLoaderModule,
        'scripts/util/SimpleMutex.js':window.__stMutexModule,
        'scripts/power-user.js':window.__stPowerUserModule,
        'scripts/utils.js':window.__stUtilsModule,
        'scripts/i18n.js':window.__stI18nModule,
        'scripts/tokenizers.js':window.__stTokenizersModule,
        'scripts/reasoning.js':window.__stReasoningModule,
        'scripts/sse-stream.js':window.__stSSEModule,
        'scripts/templates.js':window.__stTemplatesModule,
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
      const formParameters=new WeakMap();
      function schema(fields,local=false) {
        if (!Array.isArray(fields)) return fields || {type:'object',properties:{}};
        const properties=Object.create(null),required=[];
        for (const row of fields) if(row && row.name) {
          // A form row can contain local editor data. Keep its existing wire
          // representation and check the richer row only at the handler.
          properties[row.name]={...(local?row:{}),type:row.type || 'string',description:row.description || ''};
          if (row.required && !Array.isArray(row.required)) required.push(row.name);
        }
        return {type:'object',properties,required};
      }
      // The wire can be edited independently of the registered handler.
      // ToolManager also accepts direct calls that never passed through fetch.
      function checkedToolArgs(tool,args) {
        const root=schema(formParameters.get(tool.parameters) ?? tool.parameters,true);
        const object=x=>x!==null && typeof x==='object' && !Array.isArray(x);
        const equal=(a,b)=>a===b || (!!a && !!b && typeof a==='object' && typeof b==='object' &&
          Array.isArray(a)===Array.isArray(b) && Object.keys(a).length===Object.keys(b).length &&
          Object.keys(a).every(k=>own(b,k) && equal(a[k],b[k])));
        const type=(v,t)=>t==='null'?v===null:t==='object'?object(v):t==='array'?Array.isArray(v):
          t==='integer'?Number.isInteger(v):t==='number'?Number.isFinite(v):
          t==='string' || t==='boolean'?typeof v===t:true;
        function matches(v,r,refs) {
          let visited;
          while(object(r)) {
            if(v===null && r.nullable===true)return true;
            const ref=r.$ref;
            if(typeof ref!=='string')return constraints(v,r,visited || refs);
            if(Object.keys(r).length>1 && !constraints(v,r,visited || refs))return false;
            visited ??= new Set(refs);
            if(visited.has(ref) || (ref!=='#' && !ref.startsWith('#/')))return false;
            visited.add(ref);
            let node=root;
            if(ref!=='#')for(const part of decodeURIComponent(ref.slice(2)).split('/')) {
              const k=part.replace(/~1/g,'/').replace(/~0/g,'~');
              if(node==null || !own(node,k))return false;
              node=node[k];
            }
            r=node;
          }
          return r!==false;
        }
        function constraints(v,r,refs) {
          const same=rule=>matches(v,rule,refs);
          if(r.type && ![].concat(r.type).some(t=>type(v,t)))return false;
          if(Array.isArray(r.enum) && !r.enum.some(x=>equal(v,x)) || own(r,'const') && !equal(v,r.const))return false;
          if(Array.isArray(r.allOf) && !r.allOf.every(same) || Array.isArray(r.anyOf) && !r.anyOf.some(same) ||
            Array.isArray(r.oneOf) && r.oneOf.filter(same).length!==1 || own(r,'not') && same(r.not))return false;
          if(own(r,'if') && !same(same(r.if)?r.then:r.else))return false;
          const count=(n,key)=>!(n<r['min'+key] || n>r['max'+key]);
          if(object(v)) {
            if(!count(Object.keys(v).length,'Properties') || Array.isArray(r.required) && r.required.some(k=>!own(v,k)))return false;
            for(const [k,item] of Object.entries(v)) {
              let declared=own(r.properties || {},k);
              if(declared && !matches(item,r.properties[k]))return false;
              for(const [p,node] of Object.entries(r.patternProperties || {}))if(new RegExp(p,'u').test(k)) {
                if(!matches(item,node))return false;
                declared=true;
              }
              if(!declared && !matches(item,r.additionalProperties))return false;
            }
          } else if(Array.isArray(v)) {
            if(!count(v.length,'Items'))return false;
            const tuple=Array.isArray(r.items), prefix=r.prefixItems || (tuple?r.items:[]);
            if(!v.every((item,i)=>matches(item,i<prefix.length?prefix[i]:tuple?r.additionalItems:r.items)))return false;
            if(r.uniqueItems===true) {
              const canonical=(_,x)=>object(x)?Object.fromEntries(Object.keys(x).sort().map(k=>[k,x[k]])):x;
              const seen=new Set();
              for(const item of v) {
                const key=JSON.stringify(item,canonical);
                if(seen.has(key))return false;
                seen.add(key);
              }
            }
          } else if(typeof v==='number') {
            if(!Number.isFinite(v) || v<r.minimum || v>r.maximum ||
               (typeof r.exclusiveMinimum==='number'?v<=r.exclusiveMinimum:r.exclusiveMinimum===true && v===r.minimum) ||
               (typeof r.exclusiveMaximum==='number'?v>=r.exclusiveMaximum:r.exclusiveMaximum===true && v===r.maximum))return false;
            if(r.multipleOf>0) {
              const q=v/r.multipleOf;
              if(!Number.isFinite(q) || Math.abs(q-Math.round(q))>Number.EPSILON*Math.abs(q))return false;
            }
          } else if(typeof v==='string') {
            if(r.minLength!=null || r.maxLength!=null) {
              let length=0;
              for(const scalar of v)length++;
              if(!count(length,'Length'))return false;
            }
            if(typeof r.pattern==='string' && !new RegExp(r.pattern,'u').test(v))return false;
          }
          return true;
        }
        if(!object(args) || !matches(args,root))throw new Error('Invalid tool arguments');
        return args;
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
            if(Array.isArray(f.parameters))formParameters.set(definition.parameters,f.parameters);
          }
          if (definition) {
            registerFunctionTool(definition);
            presetTools.add(definition);
          }
          else if (!tools.has(binding.resolvedName)) throw new Error('Missing tool');
        } catch (error) {report('tool','SPreset',{scope:'processor',cause:failureReason(error)});}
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
      const newReply=()=>({request:null,tools:new Map(),conflicts:new Set(),wrappers:new Set(),handled:new Set(),raw:'',visible:'',hold:'',state:{},incremental:false,active:true});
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
      async function prepareRequest(request,reply=standalone=newReply(),boundNativeNames,turnID,extraPrompts) {
        const temporaryPromptKeys=[];
        if (Array.isArray(extraPrompts)) {
          for (const item of extraPrompts) {
            const key=String(item?.id ?? '').trim();
            const value=String(item?.value ?? '');
            if (!key || !value.trim() || own(localPrompts,key)) continue;
            localPrompts[key]={
              value,
              position:Number.isFinite(Number(item.position))?Number(item.position):1,
              depth:Number.isFinite(Number(item.depth))?Number(item.depth):4,
              scan:false,
              role:Number.isFinite(Number(item.role))?Number(item.role):0
            };
            temporaryPromptKeys.push(key);
          }
        }
        try {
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
            if (!registration.missing) report('interceptor',id,{scope:'plugin',cause:'missing'});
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
          } catch (error) {
            report('interceptor',id,{scope:'plugin',cause:failureReason(error)});
            throw new Error('Interceptor failed');
          }
          if (stopImmediately) break;
        }
        if (cancelled) throw new Error('Generation aborted');
        async function requestEvent(type,payload,...args) {
          if(!turnID)return events.emit(type,payload,...args);
          const audit={};
          requestInputs.set(payload,audit);
          try {await events.emit(type,payload,...args);}
          finally {requestInputs.delete(payload);}
          if(!audit.failed)return;
          // A failed observer is isolated from subsequent processors only
          // after the host has checked this event's own staged writes.
          checkReply(reply);
          if(audit.partial)throw new Error('Incomplete request event');
          await drainWrites(true);
          checkReply(reply);
          if(!await call({type:'requestEventBoundary',turnReqId:turnID}))
            throw new Error('Incomplete request event');
          checkReply(reply);
        }
        if (types.GENERATE_BEFORE_COMBINE_PROMPTS) {
          const payload={chat:req.messages,dryRun:false};
          await requestEvent(types.GENERATE_BEFORE_COMBINE_PROMPTS,payload);
          if (Array.isArray(payload.chat)) req.messages=payload.chat;
        }
        if (types.CHAT_COMPLETION_PROMPT_READY) {
          const ready={chat:req.messages,dryRun:false};
          await requestEvent(types.CHAT_COMPLETION_PROMPT_READY,ready);
          if (Array.isArray(ready.chat)) req.messages=ready.chat;
        }
        if (types.GENERATE_AFTER_DATA) {
          const data={prompt:req.messages};
          await requestEvent(types.GENERATE_AFTER_DATA,data,false);
          if (!Array.isArray(data.prompt)) throw new Error('Expected chat messages in prompt');
          req.messages=data.prompt;
        }
        if (types.CHAT_COMPLETION_SETTINGS_READY) await requestEvent(types.CHAT_COMPLETION_SETTINGS_READY,req);
        const legacy=body=>body.functions!=null || body.function_call!=null;
        const disabled=body=>body.tool_choice==='none' || body.function_call==='none';
        const checkFormat=body=>{
          if (legacy(body) && (body.tools!=null || body.tool_choice!=null)) throw new Error('Mixed tool protocols');
        };
        checkFormat(req);
        const nativeNames=new Set(boundNativeNames ?? (request.tools || request.functions || []).map(t=>t.function?.name || t.name));
        for (const [name,tool] of tools) {
          if (config.toolMode===false || disabled(request) || disabled(req)) break;
          if (typeof tool.shouldRegister==='function' && !(await tool.shouldRegister())) continue;
          if (nativeNames.has(name) || ambiguousTools.has(name)) {reply.conflicts.add(name);continue;}
          const old=legacy(req);
          const declarations=old ? (req.functions ||= []) : (req.tools ||= []);
          if (!declarations.some(t=>(t.function?.name || t.name)===name)) {
            const fn={name,description:String(tool.description || name),parameters:copy(schema(tool.parameters))};
            declarations.push(old ? fn : {type:'function',function:fn});
          }
          reply.tools.set(name,tool);
        }
        const declared=body=>new Set((body.tools || body.functions || []).map(t=>t.function?.name || t.name));
        const beforeFinal=declared(req);
        const final=processors.FinalRequestProcessing;
        const yjIllustrationNotes=Array.isArray(req.messages)
          ? req.messages.filter(m=>m && m.role==='system' && typeof m.content==='string' && m.content.includes('[img:'))
          : [];
        if (final?.enabled && final.script?.trim()) {
          let invalid=false;
          try {
            const payload={request:req,context:baseContext()};
            const result=await processHook(final.script,payload,['request','context']);
            req=result?.request ?? result ?? payload.request;
            invalid=!req || typeof req!=='object' || !Array.isArray(req.messages);
            if (invalid) throw new Error('Invalid request draft');
            if (yjIllustrationNotes.length) {
              const hasImg=req.messages.some(m=>m && typeof m.content==='string' && m.content.includes('[img:'));
              if (!hasImg) {
                for (const note of yjIllustrationNotes) req.messages.push(copy(note));
              }
            }
          } catch (error) {
            report('request','SPreset',{scope:'processor',cause:invalid?'invalidResult':failureReason(error)});
            throw new Error('Request processor failed');
          }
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
          reply.conflicts.clear();
        } else {
          const offered=declared(req), output=processors.OutputPreprocessing;
          for(const [name,tool] of reply.tools) {
            if(!offered.has(name) || tools.get(name)!==tool) reply.tools.delete(name);
            if(ambiguousTools.has(name))reply.conflicts.add(name);
          }
          // A formatter-only declaration must come from the preset's own
          // request processor. Never treat an arbitrary fetch edit as a tool.
          if(config.toolMode!==false && output?.enabled && output.consumeToolCalls &&
             output.toolCallFormatter?.enabled && output.toolCallFormatter.script?.trim()) {
            for(const name of offered) if(!beforeFinal.has(name) && !tools.has(name) &&
                !nativeNames.has(name)) reply.wrappers.add(name);
          }
        }
        reply.request=req;
        return req;
        } finally {
          for (const key of temporaryPromptKeys) {
            if (!trackedPrompts.has(key)) delete localPrompts[key];
          }
        }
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
        } catch (error) {
          checkReply(reply);
          reply.outputIssue={pluginID:'SPreset',scope:'processor',cause:failureReason(error)};
          throw new Error('Output processor failed');
        }
      }
      async function processPartial(reply,delta,redraw) {
        return renderOutput(reply,redraw?delta:reply.raw+delta,[],false,redraw);
      }
      async function processReply(text,calls,nativeNames,reply={...newReply(),request:standalone.request,tools:standalone.tools,conflicts:standalone.conflicts},formatOnly=[]) {
        const cfg=processors.OutputPreprocessing || {};
        const handled=[], results=[];
        let output=String(text || '');
        checkReply(reply);
        // Validate every callback before invoking the first one. The frozen
        // registration must still be the one mounted in the current page.
        const seen=new Set(), plan=[];
        for (const call of calls) {
          if (!call.id || seen.has(call.id) || reply.handled.has(call.id)) throw new Error('Duplicate call');
          seen.add(call.id);
          if (reply.conflicts.has(call.name) || ambiguousTools.has(call.name)) throw new Error('Ambiguous tool');
          if (nativeNames.includes(call.name)) continue;
          const tool=reply.tools.get(call.name);
          const wrapper=formatOnly.includes(call.name) && reply.wrappers.has(call.name) && !tools.has(call.name);
          if (config.toolMode===false || (!wrapper && (!tool || tools.get(call.name)!==tool))) throw new Error('No handler for tool');
          const args=JSON.parse(call.arguments);
          if(!args || typeof args!=='object' || Array.isArray(args)) throw new Error('Invalid tool arguments');
            if(!wrapper)checkedToolArgs(tool,args);
          plan.push({call,tool,args,wrapper});
        }
        for (const {call,tool,args,wrapper} of plan) {
          checkReply(reply);
          reply.handled.add(call.id);
          if(wrapper) {
            // Pass only to the explicitly enabled formatter. No tool action,
            // no implicit conversion of arguments into visible story text.
            results.push({id:call.id,name:call.name,arguments:call.arguments,args,stealth:true,
                          type:'function',function:{name:call.name,arguments:call.arguments}});
            handled.push(call.id);
            continue;
          }
          try {
            if(tools.get(call.name)!==tool || ambiguousTools.has(call.name))throw new Error('Registration changed');
            const result=await tool.action(args);
            checkReply(reply);
            const formatted=typeof tool.formatMessage==='function' ? await tool.formatMessage(args) : null;
            checkReply(reply);
            results.push({id:call.id,name:call.name,arguments:call.arguments,args,result,formatted,stealth:tool.stealth===true,
                          type:'function',function:{name:call.name,arguments:call.arguments}});
            handled.push(call.id);
          } catch (error) {
            checkReply(reply);
            reply.outputIssue={kind:'tool',cause:failureReason(error),
              ...(presetTools.has(tool)?{pluginID:'SPreset',scope:'processor'}:{})};
            throw new Error('Tool failed');
          }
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
          } catch (error) {
            checkReply(reply);
            reply.outputIssue={kind:'formatter',pluginID:'SPreset',scope:'processor',cause:failureReason(error)};
            throw new Error('Formatter failed');
          }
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
      // BEGIN live extension settings
      // References, option values, validators and callbacks stay inside the running document.
      // Swift receives only presentation data, indices and a revocable per-control ticket.
      function extensionForms(items, aliases, post) {
        const loaded=new Set(), owners=new WeakMap(), declarations=new Map();
        let tickets=new WeakMap();
        const choiceIDs=new WeakMap(), tabIDs=new WeakMap();
        const containers='#extensions_settings,#extensions_settings2';
        const selector='input,select,textarea,[role="switch"][aria-checked],[role="checkbox"][aria-checked]';
        const protectedNodes='[inert],[data-private],[data-sensitive],[data-native-settings="off"],[contenteditable=""],[contenteditable="true" i],[contenteditable="plaintext-only" i],.monaco-editor,.CodeMirror';
        const sensitive='[hidden],[aria-hidden="true"],'+protectedNodes;
        const blocked=(node,pane)=>{
          const target=node.closest(sensitive);
          return !!target && (target!==pane || pane.matches(protectedNodes) || !!pane.parentElement?.closest(sensitive));
        };
        const scope=value=>['global','preset','card','character','session','chat'].includes(value)?value:null;
        const booleanControl=node=>!node.matches('input,select,textarea') && node.matches('[role="switch"],[role="checkbox"]') &&
          ['true','false'].includes(node.getAttribute('aria-checked')) && !node.querySelector('input,select,textarea') &&
          !node.closest('a[href],[data-command]') && !(node.type==='submit' && node.form);
        const secret=/(?:password|passphrase|passwd|api.?key|access.?key|(?:^|\s)key(?:$|\s)|secret|private.?key|credential|enable.?(?:scripts?|plugins?)|启用脚本|启用插件|允许脚本|token(?!s?\s*(?:count|limit|length))|bearer|auth(?:orization)?\b|oauth|session.?id|cookie|webhook|endpoint|(?:allow|enable).*(?:network|upload|remote|fetch)|permission|consent|trust|api.?url|server.?url|密钥|密碼|密码|口令|令牌|访问凭证|私钥|登录|认证|授权|权限|外部联网|允许联网|信任|上传|回调地址|接口地址)/i;
        const privateText=/(?:[a-z]+:\/\/\S+|(?:^|\s)(?:sk-|ghp_|eyJ)[a-zA-Z0-9_-]{8,}|[a-zA-Z0-9_=-]{36,})/i;
        const clean=s=>String(s??'').replace(/\s+/g,' ').trim();
        const canonical=s=>clean(s).normalize('NFKC').toLowerCase().replace(/[\s_.-]/g,'');
        const roots=()=>Array.from(window.document?.querySelectorAll?.(containers) || []).flatMap(node=>Array.from(node.children || []));
        const names=item=>[...new Set(aliases(item).map(canonical).filter(Boolean))];
        // An alias shared by distinct packages never identifies either of them.
        const possible=name=>items.filter(item=>!item.disabled && !item.library && names(item).includes(canonical(name)));
        const text=(node,pane)=>{
          if(!node || blocked(node,pane))return '';
          if(!node.childElementCount)return clean(node.textContent);
          const copy=node.cloneNode(true);
          for(const part of copy.querySelectorAll('script,style,template,input,textarea,select,button,'+sensitive))part.remove();
          return clean(copy.textContent);
        };
        function belongs(root,item) {
          const explicit=[root.dataset?.extension,root.dataset?.pluginId,root.dataset?.extensionId].filter(Boolean);
          if(explicit.length)return explicit.every(name=>{
            const match=possible(name);
            return match.length===1 && match[0]===item;
          });
          const header=root.querySelector('.inline-drawer-header b,.inline-drawer-header strong');
          const plain=Array.from(header?.childNodes || []).filter(n=>n.nodeType===3).map(n=>n.textContent).join('');
          const candidates=new Set();
          for(const value of [root.id,root.id.replace(/[-_](?:settings|panel|extension)$/i,''),plain,text(header)])
            if(value)for(const entry of possible(value))candidates.add(entry);
          for(const [key,schema] of declarations) {
            if(schema.root===root || (typeof schema.root==='string' && schema.root && schema.root===root.id))
              for(const entry of possible(key))candidates.add(entry);
          }
          if(candidates.size)return candidates.size===1 && candidates.has(item);
          return owners.get(root)===item;
        }
        const schemasFor=item=>[...declarations].filter(([key])=>names(item).includes(key) &&
          possible(key).length===1).map(([,schema])=>schema);
        const rootsFor=item=>roots().filter(root=>belongs(root,item));
        let serial=0, watch=null, observer=null, scheduled=null, busy=false, watchedRoots=[];
        const inScope=node=>watchedRoots.some(root=>root.contains(node));
        function inputChanged(event) { if(inScope(event.target))changed(); }
        function changed() {
          if(!watch || scheduled!=null)return;
          scheduled=setTimeout(()=>{
            scheduled=null;
            if(watch)post({type:'pluginSettingsChanged'});
          },60);
        }
        function disconnect() {
          if(observer) {
            mutationsChanged(observer.takeRecords());
            observer.disconnect();
          }
          watch=null;
          if(scheduled!=null)clearTimeout(scheduled);
          scheduled=null;
          window.document?.removeEventListener?.('input',inputChanged,true);
          window.document?.removeEventListener?.('change',inputChanged,true);
        }
        const privacyAttributes=['inert','data-private','data-sensitive','data-native-settings','contenteditable','type','autocomplete'];
        const ownerAttributes=['id','data-extension','data-plugin-id','data-extension-id'];
        function pause() {
          if(!watch)return;
          disconnect();
          // The original panel uses the same document. Keep unchanged controls
          // identifiable, but retire edits across even brief privacy/owner changes.
          if(observer)for(const parent of document.querySelectorAll(containers))observer.observe(parent,{
            subtree:true,attributes:true,attributeOldValue:true,attributeFilter:[...ownerAttributes,...privacyAttributes]
          });
        }
        function stop() {
          disconnect();
          observer=null;
          watchedRoots=[];
          tickets=new WeakMap();
        }
        function mutationsChanged(mutations) {
          let dirty=false;
          const expired=new Set();
          for(const record of mutations) {
            const {target,attributeName,type}=record;
            // A previously unowned panel can acquire this plugin's identity.
            const owner=ownerAttributes.includes(attributeName) && target.parentElement?.matches(containers);
            if(!inScope(target) && !target.matches?.(containers) &&
               !owner && !(!watchedRoots.length && type==='childList'))continue;
            // A field can leave and return between coalesced reads. Do not
            // detach a draft just because a render repeated the same attribute.
            if(owner || privacyAttributes.includes(attributeName)) {
              if(record.oldValue===target.getAttribute(attributeName))continue;
              expired.add(target);
            }
            dirty=true;
          }
          for(const target of expired) {
            tickets.delete(target);
            if(target.matches('optgroup,option'))tickets.delete(target.closest('select'));
            for(const field of target.querySelectorAll(selector))tickets.delete(field);
          }
          return dirty;
        }
        function observe(id) {
          if(watch===id)return;
          disconnect();watch=id;
          watchedRoots=[];
          if(typeof MutationObserver==='function') {
            observer??=new MutationObserver(mutations=>{
              // Ignore animation or log activity in other extensions.
              if(mutationsChanged(mutations))changed();
            });
            for(const parent of document.querySelectorAll(containers))observer.observe(parent,{
              childList:true,subtree:true,characterData:true,attributes:true,attributeOldValue:true,
              attributeFilter:['style','class','hidden','disabled','readonly','required','checked','selected',
              'value','min','max','step','title','aria-label','aria-hidden','aria-disabled','aria-readonly','aria-checked',
              'role','aria-selected','aria-controls','aria-labelledby','aria-describedby','name','form','for','label','href',
              'pattern','minlength','maxlength','multiple','placeholder','data-setting','data-setting-label','data-setting-scope',
              'data-setting-title','data-description','data-setting-group','data-group-label','data-requires-reload','data-command',
              ...ownerAttributes,...privacyAttributes]
            });
          }
          document.addEventListener('input',inputChanged,true);
          document.addEventListener('change',inputChanged,true);
        }
        // Extensions may attach metadata to real fields or publish explicitly typed live controls.
        // Nothing in extension_settings or a helper's private variable store is enumerated.
        function register(name, declaration) {
          const key=canonical(name);
          if(!key || !declaration || !Array.isArray(declaration.fields))return;
          declarations.set(key,declaration);
          changed();
          return {refresh:changed,remove:()=>{if(declarations.get(key)===declaration){declarations.delete(key);changed();}}};
        }
        function visible(node,root,pane) {
          if(!node.isConnected || blocked(node,pane))return false;
          for(let cur=node;cur;cur=cur.parentElement) {
            const style=getComputedStyle(cur);
            if(style.visibility==='hidden' || style.visibility==='collapse' ||
               (style.display==='none' && cur!==pane && !cur.matches('.inline-drawer-content')))return false;
            if(cur===root)break;
          }
          return true;
        }
        const disabled=node=>node.matches(':disabled') || !!node.closest('[aria-disabled="true"]');
        // Use explicit tab relationships or a matching Vue v-show strip.
        // Never activate a plugin, inspect component data or probe it with clicks.
        function discoverTabs(root,tabs,panels) {
          const found=[];
          const register=(button,pane,selected)=>{
            if(!visible(button,root) || (pane && panels.has(pane)))return;
            const title=clean(button.getAttribute('aria-label') || text(button) || button.title);
            if(!title || secret.test(title) || privateText.test(title))return;
            if(!tabIDs.has(button))tabIDs.set(button,'tab-'+(++serial));
            const tab={id:tabIDs.get(button),title,selected,disabled:disabled(button)};
            found.push({button,tab});
            if(pane)panels.set(pane,tab);
          };
          for(const strip of root.querySelectorAll('[role="tablist"]')) {
            const buttons=Array.from(strip.querySelectorAll('[role="tab"]')).filter(n=>n.closest('[role="tablist"]')===strip);
            const panes=Array.from(root.querySelectorAll('[role="tabpanel"]'));
            for(const button of buttons) {
              const id=button.getAttribute('aria-controls');
              const targets=panes.filter(p=>id?p.id===id:button.id && p.getAttribute('aria-labelledby')===button.id);
              if(targets.length>1 || (!id && !targets.length))continue;
              const pane=targets[0];
              const selected=button.hasAttribute('aria-selected') ? button.getAttribute('aria-selected')==='true':
                !!pane && visible(pane,root);
              register(button,pane,selected);
            }
          }
          const strips=new Set(Array.from(root.querySelectorAll('div.cursor-pointer'),n=>n.parentElement));
          for(const strip of strips) {
            const buttons=Array.from(strip.children);
            if(strip===root || buttons.length<2 || !buttons.every(b=>b.matches('div.cursor-pointer') &&
              !b.matches('[role],[data-command]') && !b.querySelector(selector+',a,button,[data-command]')))continue;
            let match=null;
            for(let box=strip.nextElementSibling;box;box=box.nextElementSibling) {
              if(box.childElementCount!==buttons.length)continue;
              const panes=Array.from(box.children);
              const flag=Object.getOwnPropertySymbols(panes[0]).find(k=>k.description==='_vsh');
              if(!flag || !panes.every(p=>Object.getOwnPropertyDescriptor(p,flag)?.value===(p.style.display==='none')) ||
                panes.filter(p=>p.style.display!=='none').length!==1)continue;
              if(match){match=null;break;}
              match=panes;
            }
            if(match)buttons.forEach((button,i)=>register(button,match[i],match[i].style.display!=='none'));
          }
          // Mixed tab systems share the original panel's reading order.
          found.sort((a,b)=>a.button===b.button?0:
            (a.button.compareDocumentPosition(b.button)&Node.DOCUMENT_POSITION_FOLLOWING)?-1:1);
          for(const {tab} of found)tabs.push(tab);
        }
        function description(node,root,field,pane) {
          const aria=key=>(node.getAttribute(key) || '').split(/\s+/).map(id=>{
            const ref=document.getElementById(id);
            return ref && root.contains(ref) && !ref.closest('[data-private],[data-sensitive]') ? text(ref,pane) : '';
          }).filter(Boolean).join(' ');
          let title=clean(field?.label || node.dataset.settingLabel || node.getAttribute('aria-label') ||
            aria('aria-labelledby') || Array.from(node.labels || [],label=>text(label,pane)).find(Boolean));
          let note=clean(field?.description || node.dataset.description || aria('aria-describedby'));
          // A custom switch commonly uses an empty <label> to paint its track.
          // Use its neighbouring title only when it describes exactly one input.
          for(let box=node.parentElement;box && root.contains(box) && !title;box=box.parentElement) {
            if(box.querySelectorAll(selector).length!==1)break;
            const part=box.querySelector('[class$="--title"],[class*="--title "],.setting-title,.setting-label,[data-setting-title],.label');
            if(part && !blocked(part,pane)) {
              title=text(part,pane);
              if(!note)note=text(box.querySelector('small,.description,.setting-description,[data-description]') || part.nextElementSibling,pane);
            }
            if(box===root)break;
          }
          if(!title && booleanControl(node))title=text(node,pane);
          if(!title)title=clean(node.title);
          if(!note && node.title && node.title!==title)note=clean(node.title);
          const parent=node.closest('fieldset,[role="group"],[role="radiogroup"],[data-setting-group]');
          const group=clean(field?.group || parent?.dataset.settingGroup || parent?.getAttribute('aria-label') ||
            text(parent?.querySelector(':scope > legend'),pane));
          return {title,note,group};
        }
        function numeric(value) {
          if(value==null || value==='')return null;
          const n=Number(value);
          return Number.isFinite(n)?n:null;
        }
        function scan(id) {
          // Only controls that were also eligible on the last read can
          // keep their ticket. Detached nodes never need a strong reference.
          if(observer)mutationsChanged(observer.takeRecords());
          const prior=tickets;
          tickets=new WeakMap();
          const matches=[...loaded].filter(item=>item.id===id);
          const rows=[], records=new Map();
          const panels=new Map(), reply={rows,tabs:[],state:'unavailable'};
          if(matches.length!==1)return {reply,records};
          const item=matches[0];
          const schemas=schemasFor(item);
          const fields=schemas.flatMap(schema=>schema.fields).filter(field=>field && typeof field.id==='string');
          const hints=Array.isArray(item.manifest?.settingsFields)?item.manifest.settingsFields:[];
          const bound=new Set();
          function control(node,root) {
            const identifies=f=>f.element===node || (node.id && node.id===f.id) ||
              (node.dataset.setting && node.dataset.setting===f.id) || (node.name && node.name===f.id);
            const live=fields.filter(identifies);
            for(const field of live)bound.add(field);
            const metadata=live.concat(hints.filter(identifies));
            const field=metadata.find(f=>f.element===node || f.id===node.id || f.id===node.dataset.setting) || metadata[0];
            const key=[node.id,node.name,node.dataset.setting,node.getAttribute('autocomplete'),node.placeholder,field?.id].join(' ');
            let pane=node.parentElement;
            while(pane && pane!==root && !panels.has(pane))pane=pane.parentElement;
            const tab=panels.get(pane);
            if(!tab || tab.selected)pane=null;
            if(!visible(node,root,pane) || metadata.some(f=>f.hidden || f.private || f.sensitive) || secret.test(key) ||
               node.matches('[autocomplete*="password" i],[autocomplete*="cc-" i],[autocomplete="one-time-code"]'))return null;
            return {field,key,pane,tab:tab?.id,group:metadata.find(f=>f.id===node.name),
              disabled:disabled(node) || !!tab?.disabled || metadata.some(f=>f.disabled),
              readOnly:!!node.readOnly || !!node.closest('[aria-readonly="true"]') || metadata.some(f=>f.readOnly),
              reload:node.dataset.requiresReload==='true' || metadata.some(f=>f.requiresReload)};
          }
          function append(ref,row,options,apply,signature) {
            if(!row.title || secret.test([row.title,row.note,row.group,row.key].join(' ')) ||
               privateText.test([row.title,row.note,row.group,...row.values].join(' ')) ||
               options.some(opt=>!opt.title || privateText.test(opt.title) || secret.test(opt.title)))return;
            delete row.key;
            row.options=options;
            const digest=JSON.stringify([row,signature]);
            let ticket=prior.get(ref);
            if(!ticket || ticket.digest!==digest || ticket.item!==item) {
              ticket={item,digest,id:ticket?.id || String(++serial),revision:String(++serial)};
            }
            tickets.set(ref,ticket);
            row.id=ticket.id;row.revision=ticket.revision;
            rows.push(row);
            records.set(row.id,{row,apply});
          }
          const formRoots=rootsFor(item);
          if(watch===id)watchedRoots=formRoots;
          const radioSeen=new Set();
          for(const root of formRoots) {
            discoverTabs(root,reply.tabs,panels);
            const inputs=Array.from(root.querySelectorAll(selector));
            if(root.matches(selector))inputs.unshift(root);
            for(const node of inputs) {
              if(radioSeen.has(node))continue;
              const info=control(node,root);
              if(!info)continue;
              const {field,key}=info;
              const ariaSwitch=booleanControl(node);
              const kind=ariaSwitch?'toggle':({checkbox:'toggle',radio:'radio','select-one':'select','select-multiple':'multi',
                number:'number',range:'range',text:'text',textarea:'textarea'})[node.type];
              if(!kind || node.indeterminate)continue;
              const desc=description(node,root,field,info.pane);
              const row={...desc,kind,key,tab:info.tab,values:[],disabled:info.disabled,
                scope:scope(field?.scope || node.dataset.settingScope || node.closest('[data-setting-scope]')?.dataset.settingScope),
                readOnly:info.readOnly,reload:info.reload};
              let choices=[],options=[];
              if(kind==='radio') {
                if(!node.name)continue;
                const members=inputs.filter(n=>n.type==='radio' && n.name===node.name && n.form===node.form);
                members.forEach(n=>radioSeen.add(n));
                if(Array.from(document.getElementsByName(node.name)).some(n=>n.type==='radio' && n.form===node.form && !members.includes(n)))continue;
                const visibleMembers=members.map(n=>({n,meta:n===node?info:control(n,root)})).filter(m=>m.meta);
                // A hidden selection cannot safely be cleared by choosing another option.
                if(visibleMembers.some(m=>m.meta.tab!==info.tab) || members.some(n=>n.checked && !visibleMembers.some(m=>m.n===n)))continue;
                choices=visibleMembers.map(m=>m.n);
                options=visibleMembers.map(({n,meta})=>({
                  title:description(n,root,meta.field===meta.group?null:meta.field,meta.pane).title,
                  disabled:meta.disabled || meta.readOnly
                }));
                row.title=clean(info.group?.label || node.dataset.groupLabel || desc.group);
                if(row.title===row.group)row.group='';
                row.disabled=options.every(o=>o.disabled);
                row.readOnly=visibleMembers.some(({n,meta})=>n.checked && meta.readOnly);
                row.reload=visibleMembers.some(({meta})=>meta.reload);
                row.values=choices.flatMap((n,i)=>n.checked?[String(i)]:[]);
              } else if(kind==='multi' || kind==='select') {
                choices=Array.from(node.options);
                if(!choices.length || choices.some(opt=>blocked(opt,info.pane)))continue;
                options=choices.map(opt=>({title:clean(opt.label),disabled:disabled(opt)}));
                row.values=choices.flatMap((n,i)=>n.selected?[String(i)]:[]);
              } else {
                const checked=ariaSwitch?node.getAttribute('aria-checked')==='true':node.checked;
                row.values=[kind==='toggle'?(checked?'1':'0'):node.value];
                if(kind==='range' || kind==='number') {
                  row.min=numeric(node.min)??(kind==='range'?0:null);
                  row.max=numeric(node.max)??(kind==='range'?100:null);
                  row.step=node.step==='any'?null:numeric(node.step)??1;
                }
              }
              append(node,row,options,values=>{
                if(kind==='toggle' || kind==='radio') {
                  (kind==='toggle'?node:choices[Number(values[0])]).click();
                } else {
                  const set=target=>{
                    if(choices.length)Array.from(target.options).forEach((opt,i)=>{opt.selected=values.includes(String(i));});
                    else target.value=values[0];
                  };
                  // Browser constraint validation skips minLength/maxLength on programmatic edits.
                  if((kind==='text' || kind==='textarea') && ((node.maxLength>=0 && values[0].length>node.maxLength) ||
                     (node.minLength>0 && values[0].length && values[0].length<node.minLength)))return false;
                  const probe=node.cloneNode(true);set(probe);
                  if(kind==='range' && probe.value!==values[0]) {
                    const wanted=Number(values[0]), actual=Number(probe.value);
                    const epsilon=Number.EPSILON*Math.max(1,Math.abs(actual),Math.abs(wanted));
                    if(!Number.isFinite(wanted) || Math.abs(actual-wanted)>epsilon)return false;
                    values[0]=probe.value;
                  }
                  if(!probe.validity.valid || (!choices.length && probe.value!==values[0]))return false;
                  set(node);
                  node.dispatchEvent(new Event('input',{bubbles:true,composed:true}));
                  node.dispatchEvent(new Event('change',{bubbles:true}));
                }
                return true;
              },[key,node.pattern,node.minLength,node.maxLength,node.required,choices.map(c=>{
                if(!choiceIDs.has(c))choiceIDs.set(c,++serial);
                return [choiceIDs.get(c),c.value];
              })]);
            }
          }
          for(const field of fields) {
            if(bound.has(field) || field.element || field.hidden || field.private || field.sensitive ||
               hints.some(h=>h.id===field.id && (h.hidden || h.readOnly || h.disabled)) ||
               typeof field.onChange!=='function' || !Object.hasOwn(field,'value') ||
               !['toggle','radio','select','multi','range','number','text','textarea'].includes(field.type))continue;
            const kind=field.type, value=field.value;
            const list=['radio','select','multi'].includes(kind)?field.options:[];
            if(!Array.isArray(list) || (kind==='multi' && !Array.isArray(value)) ||
              (['multi','select','radio'].includes(kind) && (!list.length || list.some(o=>!o || !Object.hasOwn(o,'value')))) ||
              (kind==='toggle' && typeof value!=='boolean') ||
              (['text','textarea'].includes(kind) && typeof value!=='string') ||
              (['range','number'].includes(kind) && !Number.isFinite(value)))continue;
            if(list.some(opt=>opt.hidden || opt.private || opt.sensitive))continue;
            const options=list.map(opt=>({title:clean(opt.label),disabled:!!opt.disabled || !!opt.readOnly}));
            const values=list.length?list.flatMap((opt,i)=>(kind==='multi'?value.includes(opt.value):opt.value===value)?[String(i)]:[]):
              [kind==='toggle'?(value?'1':'0'):String(value??'')];
            const row={kind,values,title:clean(field.label),key:field.id,note:clean(field.description),group:clean(field.group),scope:scope(field.scope),
              disabled:!!field.disabled,readOnly:!!field.readOnly || (kind!=='multi' && list.some(o=>o.readOnly && o.value===value)),
              reload:!!field.requiresReload,
              min:numeric(field.min),max:numeric(field.max),step:numeric(field.step)};
            append(field,row,options,async next=>{
              const v=next[0];
              if(kind==='range' || kind==='number') {
                const n=numeric(v);
                if(n===null || (row.min!==null && n<row.min) || (row.max!==null && n>row.max))return false;
                if(row.step>0) {
                  const q=(n-(row.min??0))/row.step;
                  if(Math.abs(q-Math.round(q))>1e-8)return false;
                }
              }
              const val=kind==='multi'?next.map(i=>list[Number(i)].value):list.length?list[Number(v)].value:
                kind==='toggle'?v==='1':kind==='range'||kind==='number'?Number(v):v;
              return (await field.onChange(val))!==false;
            },list.map(o=>o.value));
          }
          reply.state=rows.length?'ready':formRoots.length || schemas.length?'custom':'missing';
          return {reply,records};
        }
        const equal=(a,b)=>a.length===b.length && a.every((v,i)=>v===b[i]);
        async function exchange(request) {
          if(!request || !request.plugin || busy)return {state:'busy',rows:[]};
          const id=request.plugin;
          observe(id);
          // A read already incorporates every mutation observed up to this turn.
          if(scheduled!=null){clearTimeout(scheduled);scheduled=null;}
          const {reply,records}=scan(id);
          if(!request.edit)return reply;
          const {id:key,revision,values}=request.edit;
          const record=records.get(key),row=record?.row;
          if(!row || row.revision!==revision || row.disabled || row.readOnly)return {...reply,result:'stale'};
          const refuse=()=>({...scan(id).reply,result:'refused'});
          if(!Array.isArray(values) || !values.every(v=>typeof v==='string') ||
              (row.kind!=='multi' && values.length!==1) || (row.kind==='toggle' && !['0','1'].includes(values[0])))return refuse();
          if(['multi','radio','select'].includes(row.kind)) {
            if(values.some(v=>!/^(0|[1-9]\d*)$/.test(v) || !row.options[Number(v)]) ||
               new Set(values).size!==values.length || row.options.some((opt,i)=>opt.disabled &&
               values.includes(String(i))!==row.values.includes(String(i)) && (row.kind==='multi'||values.includes(String(i)))))return refuse();
            values.sort((a,b)=>Number(a)-Number(b));
          }
          if(row.kind==='range' && numeric(values[0])!==null)values[0]=String(Number(values[0]));
          if(equal(values,row.values))return {...reply,result:'unchanged'};
          busy=true;
          try {
            if(!await record.apply(values))return refuse();
            // Let Vue/React reconcile the real element and the host's own debounce finish.
            await new Promise(resolve=>setTimeout(resolve,0));
            if(scheduled!=null){clearTimeout(scheduled);scheduled=null;}
            const next=scan(id);
            const current=next.records.get(key)?.row;
            const matched=current && (equal(current.values,values) ||
              (['number','range'].includes(row.kind) && numeric(values[0])!==null && numeric(current.values[0])===numeric(values[0])));
            return {...next.reply,result:!current?'changed':matched?'applied':'refused'};
          } catch (_) {return refuse();}
          finally {busy=false;}
        }
        const childrenOf=id=>Array.from(window.document?.getElementById?.(id)?.children || []);
        function visibleEntry(node) {
          if(!node || node.closest('[hidden],[inert],[aria-hidden="true"],script,style,template'))return false;
          const style=getComputedStyle(node);
          return style.visibility!=='hidden' && (node.getClientRects().length>0 ||
            (style.display==='contents' && Array.from(node.children).some(visibleEntry)));
        }
        function reveal(id,section='settings') {
          // Only locate existing controls. An asynchronous, anonymous menu item
          // belongs to the shared menu, never to a package guessed from its text.
          const jump=node=>{
            if(!node)return false;
            node.scrollIntoView?.({block:'start',behavior:'auto'});
            return true;
          };
          const findConsoleEntry=()=>{
            const hosts=['extensionsMenu','qr--bar','leftSendForm','rightSendForm','top-settings-holder'];
            for(const hostId of hosts){
              const found=childrenOf(hostId).find(visibleEntry);
              if(found)return found;
            }
            return Array.from(document.body?.children || []).find(node=>
              !['xb-script-buttons-bar','top-settings-holder','rm_extensions_block','qr--bar','yj-current-settings','user_avatar_block','yj-message-tools','chat','send_form','extensionsMenu','extensions_settings','extensions_settings2','leftSendForm','rightSendForm','form_sheld','options','movingDivs'].includes(node.id)
              && !node.matches('button[hidden],script,style,template')
              && visibleEntry(node));
          };
          if(section==='buttons')return jump(childrenOf('xb-script-buttons-bar').find(visibleEntry));
          if(section==='tools')return jump(childrenOf('extensionsMenu').find(visibleEntry) || findConsoleEntry());
          if(id==null)return jump(roots().find(visibleEntry) || findConsoleEntry());
          const matches=[...loaded].filter(item=>item.id===id);
          if(matches.length!==1)return false;
          const item=matches[0];
          if(section==='author') {
            const identified='[data-extension],[data-plugin-id],[data-extension-id]';
            const owned=node=>(node.matches(identified)?belongs(node,item):owners.get(node)===item);
            const direct=childrenOf('extensionsMenu').find(node=>owned(node) && visibleEntry(node));
            if(direct)return jump(direct);
            const floating=Array.from(document.querySelectorAll(identified)).find(node=>
              !node.closest('#chat,'+containers) && owned(node) && visibleEntry(node));
            if(floating)return jump(floating);
          }
          const root=rootsFor(item).find(visibleEntry);
          if(!root)return false;
          const drawer=root.matches('.inline-drawer')?root:root.querySelector('.inline-drawer');
          const header=drawer?.querySelector('.inline-drawer-toggle');
          const content=drawer?.querySelector('.inline-drawer-content');
          // Open the host's collapsed drawer without simulating a tab, a popup or a plugin action.
          if(header && content && !content.hidden && getComputedStyle(content).display==='none' &&
             (!content.style.display || header.getAttribute('aria-expanded')==='false')) {
            content.style.display='block';
            header.setAttribute('aria-expanded','true');
            const icon=header.querySelector('.inline-drawer-icon');
            icon?.classList.remove('down','fa-circle-chevron-down');
            icon?.classList.add('up','fa-circle-chevron-up');
          }
          return jump(root);
        }
        // Claim only the synchronous part of a known invocation. Never span
        // an import, a promise or a timer: another plugin may mount meanwhile.
        function during(item,invoke) {
          const before=new Set([...roots(),...childrenOf('extensionsMenu')]);
          const result=invoke();
          for(const root of [...roots(),...childrenOf('extensionsMenu')])
            if(!before.has(root) && !owners.has(root))owners.set(root,item);
          return result;
        }
        return {register,pause,stop,exchange,reveal,during,
          after(item) { if(item && !item.library && !item.disabled)loaded.add(item); }};
      }
      // END live extension settings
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
          const result=settingsPanel.during(item,()=>exports[name]());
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
        if(item.moduleURL && item.digest) {
          const bindings=beginBindings(item);
          bindings.owner=item;
          moduleBindings.set(item.digest,bindings);
        }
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
          if (item.manifest?.locales) await loadLocale(item);
          const exports=item.moduleURL ? await import(item.moduleURL) :
            await settingsPanel.during(item,()=>execute(item,item.source));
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
        } catch (error) {
          // Don't expose third-party exception text or stack traces to the host.
          const kind=item.library?'library':'load';
          let reason;
          try {
            if (!item.library && error?.name==='ReferenceError' && typeof error.message==='string') {
              const missing=/^(?:Can't find variable: (_|Popper|hljs)|(_|Popper|hljs) is not defined)$/.exec(error.message);
              const symbol=missing && (missing[1] || missing[2]);
              if (symbol && window[symbol]===undefined)
                reason=({_: 'missingLodash', Popper:'missingPopper', hljs:'missingHighlight'})[symbol];
            }
          } catch (_) {}
          report(kind,item.id,{scope:'plugin',cause:failureReason(error),...(reason?{reason}:{})});
        }
        finally {
          registrationBatch=null;
          if (completed)settingsPanel.after(item);
          if (!completed) {
            moduleBindings.get(item.digest)?.close();
            discardWorkerURLs(item);
          }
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
      // Both documents have populated the settings projection and flushed
      // ready callbacks. These notifications, unlike APP_READY, never replay.
      async function announceSettings() {
        await events.emit(types.EXTENSION_SETTINGS_LOADED);
        await events.emit(types.SETTINGS_LOADED);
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
            try {await runTask(t.id,ref.scope,false);}
            catch(error){report('load',t.id,{scope:ref.scope,cause:failureReason(error)});}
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
          catch (error) {report('task',item.id,{scope:item.scope,cause:failureReason(error)});}
        }
      }
      if (config.manual || !items.length) installPanelAPI();
      const runtime={boot,runTask,runDue,execute,executeTask,setPanelPresented,prepareRequest,newReply,processPartial,processReply,hasRequestWork,hasOutputProcessor,resetTaskOutputs,
        pluginSettings:settingsPanel.exchange,pauseSettings:settingsPanel.pause,failureReason,
        stopSettings:settingsPanel.stop,revealSettings:settingsPanel.reveal,
        drainWrites,savePreferences:()=>savePreferences(),stagePending,lockPending,resumeSetup,announceExtras,announceSettings,refreshHostBindings,
        beginGroupGeneration,endGroupGeneration,beginHostGeneration,completeHostGeneration,receiveSharedPersonas,receiveCharacterEpoch,
        beginHostTransfer,endHostTransfer,recordHostStatus,
        selectedItem:id=>items.find(item=>item.id===id) || find(id)?.task || {id,scope:'preset'},
        toolNames:()=>config.toolMode===false?[]:Array.from(tools.keys()),
        refresh:(catalogSnapshot,snapshot,persona,onConflict)=>{
          refreshVariables('chat');
          refreshVariables('global');
          refreshHostBindings('online_status','shouldWIAddPrompt');
          window.__yjReceiveMetadata(snapshot,onConflict);
          powerUser.persona_description=persona ?? catalogSnapshot?.personaDescription ?? powerUser.persona_description;
          if (catalogSnapshot && presetCatalog?.presetRegexOwner!==catalogSnapshot.presetRegexOwner) {
            presetCatalog=catalogSnapshot;
            window.__stOpenAIModule?.refreshActivePreset?.();
          }
          if (!catalogSnapshot || !Array.isArray(catalogSnapshot.names)) return;
          applyCatalog(catalogSnapshot);
          if (Array.isArray(catalogSnapshot.nativeRegexes)) {
            nativeRegexes=copy(catalogSnapshot.nativeRegexes);
            revision=catalogSnapshot.regexRevision;
            if ('globalRegexRevision' in catalogSnapshot) globalRevision=catalogSnapshot.globalRegexRevision;
          }
        }};
      // The resident shell supplies its own pending localStorage flush. Capture this
      // document's functions before third-party modules run. Reads must not save anything.
      if(typeof config.flushSettingsStorage==='function') {
        const encode=JSON.stringify, parse=JSON.parse, flush=config.flushSettingsStorage;
        const exchange=settingsPanel.exchange;
        Object.defineProperty(window,'__yjPluginForm',{value:async raw=>{
          const request=parse(raw);
          const result=await exchange(request);
          if(request.edit) {
            await drainWrites();
            flush();
          }
          return encode(result);
        }});
      }
      window.__yjRuntime=runtime;
      return runtime;
    };
    """#
}
