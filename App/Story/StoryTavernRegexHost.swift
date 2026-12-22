import Foundation
import ReaderDomain

@MainActor
enum StoryTavernRegexHost {
    static let cardDidChange = Notification.Name("StoryTavernRegexHost.cardDidChange")
    static let cardReviewTitle = "核对本局角色正则"

    static func replace(_ body: [String: Any], service: LibraryService?, sessionID: UUID, interactive: Bool,
                        speaker: StorySession?, didSaveCard: @MainActor (StorySession) -> Void,
                        currentPage: @MainActor () -> Bool) async -> (json: String, error: String?) {
        @MainActor func authorized() -> Bool {
            !Task.isCancelled && currentPage() && StoryCustomScheduledTaskStore.isMasterEnabled()
        }
        guard let service, authorized(), let scope = body["scope"] as? String,
              body["session"] as? String == sessionID.uuidString, let expected = body["revision"] as? String,
              let items = body["rows"] as? [[String: Any]] else {
            return ("null", "当前脚本无权替换本局正则")
        }
        do {
            if scope == "character" {
                guard let speaker, speaker.id == sessionID, let avatar = body["avatar"] as? String,
                      let edit = await StoryCharacterRegexEdit.capture(speaker), authorized() else {
                    return ("null", "这页没有可修改的当前角色正则")
                }
                let encoded = try JSONSerialization.data(withJSONObject: items)
                let changes = try await edit.replacement(data: encoded, avatar: avatar, revision: expected)
                try await edit.checkCurrent(using: service)
                guard authorized() else { return ("null", "页面已失效，未保存") }
                var next = edit
                var card = speaker.speakerCard
                if try edit.differs(changes) {
                    let message = try edit.review(changes)
                    let approved = StoryTavernOpenPermissions.isEnabled()
                        ? true
                        : await ask(message, title: cardReviewTitle, ok: "替换此角色规则",
                                    sessionID: sessionID, interactive: interactive)
                    guard approved, authorized() else {
                        return ("null", "未批准替换角色正则")
                    }
                    let saved = try await edit.save(changes, using: service)
                    NotificationCenter.default.post(name: cardDidChange, object: saved)
                    guard authorized(), let projected = edit.projected(saved),
                          let updated = await StoryCharacterRegexEdit.capture(projected), authorized() else {
                        return ("null", "已保存本局角色正则，请重新打开页面")
                    }
                    didSaveCard(projected)
                    next = updated
                    card = projected.speakerCard
                }
                var reply = next.access
                reply["rows"] = StoryTavernRegexBridge.imported(card?.regexRules ?? [], scope: "character")
                return (StoryTavernBrowserRuntime.payload(reply), nil)
            }
            if scope == "global" {
                let before = try await service.storyRegexRules(sessionID: sessionID)
                let bridge = StoryTavernRegexBridge(records: before, sessionID: sessionID, scope: .global)
                let changes = try bridge.replacement(items, revision: expected, lenient: StoryTavernOpenPermissions.isEnabled())
                if changes != bridge.originals {
                    let approved = StoryTavernOpenPermissions.isEnabled()
                        ? true
                        : await confirm(originals: bridge.originals, changes: changes, sessionID: sessionID, interactive: interactive)
                    guard authorized(), approved, authorized() else { return ("null", "未批准替换全局正则") }
                    try await service.store.replaceGlobalTavernRegexes(changes, originals: bridge.originals)
                    NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                }
                let updated = try await service.storyRegexRules(sessionID: sessionID)
                let next = StoryTavernRegexBridge(records: updated, sessionID: sessionID, scope: .global)
                return (StoryTavernBrowserRuntime.payload(["rows": next.rows, "revision": next.revision] as [String: Any]), nil)
            }
            guard scope == "session" else { return ("null", "不支持的正则范围") }
            let before = try await service.storyRegexRules(sessionID: sessionID)
            let bridge = StoryTavernRegexBridge(records: before, sessionID: sessionID)
            let changes = try bridge.replacement(items, revision: expected, lenient: StoryTavernOpenPermissions.isEnabled())
            if changes != bridge.originals {
                let approved = StoryTavernOpenPermissions.isEnabled()
                    ? true
                    : await confirm(originals: bridge.originals, changes: changes, sessionID: sessionID, interactive: interactive)
                guard authorized(), approved, authorized() else { return ("null", "未批准替换本局正则") }
                try await service.store.replaceTavernRegexes(changes, originals: bridge.originals, sessionID: sessionID)
                NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
            }
            let updated = try await service.storyRegexRules(sessionID: sessionID)
            let next = StoryTavernRegexBridge(records: updated, sessionID: sessionID)
            return (StoryTavernBrowserRuntime.payload(["rows": next.rows, "revision": next.revision] as [String: Any]), nil)
        } catch StoryTavernRegexBridge.Failure.unsupported {
            return ("null", "本局规则无法保存这些匹配选项，原规则已保留")
        } catch StoryTavernRegexBridge.Failure.invalid {
            return ("null", "正则表达式或执行阶段无效")
        } catch {
            return ("null", "本局规则可能已更新，请刷新后重试")
        }
    }

    private static func confirm(originals: [StoryRegexRecord], changes: [StoryRegexRecord],
                                sessionID: UUID, interactive: Bool) async -> Bool {
        let before = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        let newIDs = Set(changes.map(\.id))
        let added = changes.filter { before[$0.id] == nil }.count
        let modified = changes.filter { before[$0.id] != nil && before[$0.id] != $0 }.count
        let deleted = originals.filter { !newIDs.contains($0.id) }
        func describe(_ row: StoryRegexRecord) -> String {
            let stage = switch row.stage {
            case .source: "原文"
            case .promptHistory: "提示历史"
            case .display: "显示"
            }
            let status = row.enabled ? "开启" : "关闭"
            return "\(row.name) · \(stage) · \(status) · 优先级 \(row.priority)\n查找 \(row.pattern)\n替换 \(row.replacement)"
        }
        var sections = ["本局原有 \(originals.count) 条，申请新增 \(added) 条、修改 \(modified) 条、删除 \(deleted.count) 条。"]
        if !deleted.isEmpty { sections.append("将删除\n" + deleted.map(describe).joined(separator: "\n\n")) }
        sections.append(changes.isEmpty ? "替换后本局没有正则。" : "替换后的完整列表\n" + changes.map(describe).joined(separator: "\n\n"))
        return await ask(sections.joined(separator: "\n\n"), title: "核对正则变更", ok: "替换本局规则",
                         sessionID: sessionID, interactive: interactive)
    }

    private static func ask(_ message: String, title: String, ok: String,
                            sessionID: UUID, interactive: Bool) async -> Bool {
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: requestID, sessionID: sessionID, presentWhenInteractive: interactive,
                    title: title, message: message, kind: .regex,
                    defaultInput: "", okTitle: ok, cancelTitle: "拒绝"
                ) { accepted, _ in continuation.resume(returning: accepted) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(requestID) }
        }
    }
}
