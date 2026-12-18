import CoreFoundation
import Foundation
import ReaderDomain

/// A single operation on the cast shown in this branch. Nothing supplied by
/// a page identifies a file, another game, a persona record or an archive.
struct StoryTavernCharacterReview: Sendable {
    static let titleKey = "yuejing.chat.panelName"
    enum Target: Sendable {
        case cast
        case title(previous: String, next: String)
        case reply(revision: String, tip: UUID, direction: String, ordinal: Int?)
    }
    let target: Target
    let operation: String
    let cast: StoryCast
    let title: String
    let details: String
    let accept: String

    init?(_ message: [String: Any], session: StorySession) {
        guard message["type"] as? String == "changeProjectedCharacter",
              let id = message["session"] as? String, UUID(uuidString: id) == session.id,
              let op = message["operation"] as? String,
              var next = session.profile?.cast, next.isValid,
              let speaker = next.speaker, session.speakerID == speaker.id,
              session.speakerCard == speaker.card,
              message["avatar"] as? String == Self.avatar(speaker) else { return nil }
        let envelope: Set<String> = ["type", "callId", "pageID", "session", "epoch", "operation", "avatar"]
        let keys = Set(message.keys).subtracting(envelope)
        let present = next.presentMembers
        var scope = Target.cast
        let body: String
        switch op {
        case "rename":
            guard keys == ["previous", "name"], let name = message["name"] as? String,
                  let previous = message["previous"] as? String, Self.validName(name), name != previous,
                  !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else { return nil }
            scope = .title(previous: previous, next: name)
            title = "允许插件为本局聊天改名？"
            body = "面板中的聊天名  \(Self.quote(previous))\n改为  \(Self.quote(name))\n\n只更改本局在扩展面板中的显示名，原书名、会话编号和其他分支保留。"
            accept = "更改聊天显示名"
        case "swipe":
            guard keys == ["tip", "revision", "direction"] || keys == ["tip", "revision", "direction", "ordinal"],
                  let raw = message["tip"] as? String, let tip = UUID(uuidString: raw),
                  let revision = message["revision"] as? String, !revision.isEmpty,
                  let direction = message["direction"] as? String, ["left", "right"].contains(direction) else { return nil }
            let number = message["ordinal"] as? NSNumber
            if keys.contains("ordinal") {
                guard let number, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let value = message["ordinal"] as? Int, value >= 0 else { return nil }
            }
            scope = .reply(revision: revision, tip: tip, direction: direction, ordinal: number?.intValue)
            title = "允许插件切换本局最后一条回复？"
            body = "将随候选回复恢复对应的变量、记忆与剧情状态。当前回复仍可在剧场中选回。"
            accept = "切换候选回复"
        case "select":
            guard keys == ["target"], let target = message["target"] as? String,
                  let position = present.firstIndex(where: { Self.avatar($0) == target }),
                  present[position].id != speaker.id else { return nil }
            next.speakerID = present[position].id
            title = "允许插件切换本局讲者？"
            body = "当前讲者  \(Self.quote(speaker.card.promptName))\n切换到在场第 \(position + 1) 位  \(Self.quote(present[position].card.promptName))\n\n切换后将按新讲者的可听范围重新打开扩展面板。"
            accept = "切换讲者"
        case "user":
            guard keys == ["name"], let value = message["name"] as? String,
                  Self.validName(value), value != session.playerName,
                  let index = next.personas.firstIndex(where: { $0.id == next.personaID }) else { return nil }
            next.personas[index].name = value
            title = "允许插件更改当前玩家名？"
            body = "玩家名  \(Self.quote(session.playerName))\n改为  \(Self.quote(value))\n\n只改本局正在使用的身份，保留其他身份及历史台词。"
            accept = "更改本局玩家名"
        case "remove":
            guard keys == ["targets"], let targets = message["targets"] as? [String],
                  !targets.isEmpty, Set(targets).count == targets.count else { return nil }
            let selected = Set(targets)
            let matches = present.enumerated().filter { selected.contains(Self.avatar($0.element)) }
            guard matches.count == targets.count else { return nil }
            let names = matches.map { "第 \($0.offset + 1) 位  \(Self.quote($0.element.card.promptName))" }
            for member in matches { next.removeMember(id: member.element.id) }
            title = "允许插件从本分支移除角色？"
            let after = next.speaker.map { Self.quote($0.card.promptName) } ?? "无在场讲者"
            body = names.joined(separator: "\n") + "\n\n同时移除这些角色在本局的私人设定、关系及章节绑定。聊天记录、卡库原件和其他分支都会保留。\n移除后讲者  " + after
            accept = "仅移除本局角色"
        case "edit":
            guard keys == ["changes"], let changes = message["changes"] as? [String: Any],
                  let position = next.members.firstIndex(where: { $0.id == speaker.id }) else { return nil }
            var card = speaker.card
            guard let items = Self.apply(changes, to: &card), card != speaker.card else { return nil }
            next.members[position].card = card
            title = "允许插件修改本局讲者卡？"
            body = "讲者  \(Self.quote(speaker.card.promptName))\n\n" + items.joined(separator: "\n\n")
                + "\n\n只更新本分支的角色设定，不改卡库原件和已经开始的序幕。新的角色描述可能参与后续生成。"
            accept = "保存到本局"
        default:
            return nil
        }
        guard next.isValid else { return nil }
        target = scope
        operation = op
        cast = next
        details = "本局  \(Self.quote(session.bookTitle))\n\n" + body
    }

    private static func avatar(_ member: StoryCastMember) -> String { member.id.uuidString + ".png" }
    private static func quote(_ text: String) -> String { String(reflecting: text) }
    private static func validName(_ text: String) -> Bool {
        !text.isEmpty && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    /// Patch only public card fields already visible to the current speaker.
    /// Preserve archive identity, executable content, grants and private data.
    private static func apply(_ changes: [String: Any], to card: inout StoryCardFields) -> [String]? {
        var summary: [String] = []
        for key in changes.keys.sorted() {
            if key == "alternate_greetings" || key == "tags" {
                guard let values = changes[key] as? [String] else { return nil }
                let greetings = key == "alternate_greetings"
                let old = greetings ? card.alternateGreetings : card.tags ?? []
                if values == old { continue }
                if greetings { card.alternateGreetings = values } else { card.tags = values }
                let label = greetings ? "备选开场白" : "标签"
                summary.append("\(label)\n原有  \(old)\n改为  \(values)")
                continue
            }
            guard let text = changes[key] as? String else { return nil }
            let label: String
            let old: String
            switch key {
            case "name":
                guard validName(text) else { return nil }
                old = card.promptName
                if card.nickname?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                    label = "显示名"; card.nickname = text
                } else {
                    label = "角色名"; card.name = text
                }
            case "description": label = "描述"; old = card.description; card.description = text
            case "personality": label = "性格"; old = card.personality; card.personality = text
            case "scenario": label = "场景"; old = card.scenario; card.scenario = text
            case "first_mes": label = "开场白"; old = card.firstMessage; card.firstMessage = text
            case "mes_example": label = "示例对话"; old = card.mesExample; card.mesExample = text
            default: return nil
            }
            if text != old { summary.append("\(label)\n原有  \(quote(old))\n改为  \(quote(text))") }
        }
        return summary.isEmpty ? nil : summary
    }

    func proposedReply(from candidates: [StoryReplyCandidate]) -> StoryReplyCandidate? {
        guard case let .reply(_, _, direction, index) = target else { return nil }
        let choices = candidates.sorted { $0.id < $1.id }
        guard let current = choices.firstIndex(where: \.selected) else { return nil }
        if let index { return choices.first { !$0.selected && $0.id == index } }
        let targetIndex = direction == "left" ? current - 1 : current + 1
        guard choices.indices.contains(targetIndex) else { return nil }
        return choices[targetIndex]
    }

    @MainActor func confirm(sessionID: UUID, candidate: StoryReplyCandidate? = nil) async throws {
        if StoryTavernOpenPermissions.isEnabled() {
            if case .reply = target { guard candidate != nil else { throw CancellationError() } }
            guard !Task.isCancelled else { throw CancellationError() }
            return
        }
        let ticket = UUID()
        let message: String
        if case .reply = target {
            guard let candidate else { throw CancellationError() }
            message = details + "\n\n候选回复\n" + Self.quote(candidate.narration)
        } else {
            message = details
        }
        let approved: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { response in
                guard !Task.isCancelled else { response.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: ticket, sessionID: sessionID, presentWhenInteractive: true,
                    title: title, message: message, kind: .persona, defaultInput: "",
                    okTitle: accept, cancelTitle: "拒绝"
                ) { accepted, _ in response.resume(returning: accepted) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(ticket) }
        }
        guard approved, !Task.isCancelled else { throw CancellationError() }
    }
}
