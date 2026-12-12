import SwiftUI
import ReaderDomain

/// Roster numbers are only a visual aid. The stored binding uses UUIDs or the
/// original card's source ID, so duplicate names and later renames are unambiguous.
struct StoryWorldBookOwnerOptions {
    typealias Owner = StoryWorldBook.Owner
    struct Choice: Identifiable {
        let id: Owner
        let label: String
    }
    let choices: [Choice]
    private let labels: [Owner: String]

    init(session: StorySession?) {
        var rows = [Choice(id: .global, label: "全局 · 所有对话")]
        if let session {
            rows.append(.init(id: .session, label: "本局 · 全部成员"))
            if let cast = session.profile?.cast {
                let active = cast.speaker?.id
                for (offset, member) in cast.members.enumerated() {
                    let suffix = active == member.id ? "（当前）" : member.isPresent ? "" : "（未在场）"
                    rows.append(.init(id: .speaker(member.id), label: "讲者 \(offset + 1) · " + member.card.promptName + suffix))
                }
                for (offset, persona) in cast.personas.enumerated() {
                    let suffix = cast.activePersona?.id == persona.id ? "（当前）" : ""
                    rows.append(.init(id: .persona(persona.id), label: "玩家身份 \(offset + 1) · " + persona.name + suffix))
                }
            }
            let cards = session.profile?.cast?.members.map(\.card) ?? session.profile?.tavernCard.map { [$0] } ?? []
            var ids = [String](), positions: [String: [String]] = [:], names: [String: String] = [:]
            for (index, card) in cards.enumerated() {
                guard let id = card.sourceID, !id.isEmpty else { continue }
                if names[id] == nil { ids.append(id); names[id] = card.sourceCharacterName ?? card.name }
                positions[id, default: []].append(String(index + 1))
            }
            for id in ids {
                let peers = (positions[id] ?? []).joined(separator: "、")
                let name = (names[id] ?? "") + "（讲者 \(peers)）"
                rows.append(.init(id: .card(id), label: "本局原卡 · " + name))
                rows.append(.init(id: .sharedCard(id), label: "跨局原卡 · " + name))
            }
        }
        choices = rows
        labels = Dictionary(rows.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    func label(_ owner: Owner) -> String {
        if let label = labels[owner] { return label }
        switch owner {
        case .speaker: return "原讲者已不在名单中"
        case .persona: return "原玩家身份已不在名单中"
        case .card: return "本局原卡 · 当前名单无匹配"
        case .sharedCard: return "跨局原卡 · 需对应角色卡发言"
        case .session: return "仅本局"
        default: return "原绑定无效，请重新选择"
        }
    }
}

@MainActor
struct StoryWorldBookOwnerPicker: View {
    @Binding var selection: StoryWorldBook.Owner
    let options: StoryWorldBookOwnerOptions
    let appearance: LibraryAppearance

    var body: some View {
        Section {
            Picker("适用对象", selection: $selection) {
                if !options.choices.contains(where: { $0.id == selection }) {
                    Text(options.label(selection)).tag(selection)
                }
                ForEach(options.choices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("story.worldBook.owner")
            Text(description).font(.caption).foregroundStyle(appearance.secondary)
            if options.choices.count == 2 {
                Text("保存本局角色或玩家身份后，可在这里选择具体讲者或身份。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
        } header: {
            Text("条目归属")
        }
        .listRowBackground(appearance.surface)
    }

    private var description: String {
        switch selection {
        case .global: return "任何对话都可使用。私人设定建议绑定到本局、讲者或玩家身份。"
        case .session: return "本局切换讲者和玩家身份时仍可使用。"
        case .speaker: return "仅该成员发言时参与。改名仍然有效，其他同名角色或同卡副本不共享。"
        case .persona: return "仅使用所选玩家身份时参与。身份改名仍然有效，切换身份后暂时停用。"
        case .card: return "只在本局由同一份原卡的角色发言时参与。同卡副本共享，不按名称匹配。"
        case .sharedCard: return "所有对话中，来自同一份原卡的角色发言时均可使用。卡片内容变更后重新导入可能产生新的标识。"
        case .invalid: return "未能识别原绑定。请明确选择适用对象。"
        }
    }
}
