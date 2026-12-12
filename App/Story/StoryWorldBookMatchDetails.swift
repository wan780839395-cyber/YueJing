import Foundation
import ReaderDomain
import SwiftUI

enum StoryWorldBookSource {
    static func label(_ entry: StoryWorldBookRecord, groups: [String: String]) -> String {
        var parts = [entry.sessionID == nil ? "全局" : "本局"]
        if let card = entry.triggers?.sourceCard, !card.isEmpty { parts.append("角色卡「\(card)」") }
        if let source = entry.triggers?.sourceBook, !source.isEmpty { parts.append("世界书「\(source)」") }
        if let group = groups[entry.id] ?? entry.groupName, !group.isEmpty, group != entry.triggers?.sourceBook {
            parts.append("分组「\(group)」")
        }
        if let id = entry.triggers?.sourceEntryID, !id.isEmpty { parts.append("原编号 \(id)") }
        if parts.count == 1 { parts.append("未记录外部来源") }
        return parts.joined(separator: " · ")
    }

    static func title(_ entry: StoryWorldBookRecord) -> String {
        let label = entry.triggers?.label ?? ""
        return label.isEmpty ? entry.keywords.joined(separator: "、") : label
    }
}

@MainActor
struct StoryWorldBookMatchDetails: View {
    let row: StoryWorldBook.MatchEvidence
    let record: StoryWorldBookRecord?
    let records: [String: StoryWorldBookRecord]
    let groups: [String: String]
    let appearance: LibraryAppearance

    var body: some View {
        if let record {
            Text(StoryWorldBookSource.label(record, groups: groups))
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        if !row.origins.isEmpty {
            DisclosureGroup("查看命中原句（\(row.origins.count)）") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(row.origins.indices, id: \.self) { index in
                        let origin = row.origins[index]
                        Text(location(origin) + (origin.includesSpeaker ? " · 命中说话人" : ""))
                            .font(.caption.weight(.medium))
                        Text(keyword(origin))
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                        highlightedSentence(origin)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
                .padding(.top, 8)
            }
            .accessibilityIdentifier("story.worldBook.origin.\(row.entryIndex)")
        } else if row.reason == .accepted {
            Text(record?.constant == true ? "常驻条目" : "持续生效，无需重新命中关键词")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
    }

    private func location(_ origin: StoryWorldBook.MatchOrigin) -> String {
        let sequence = origin.sequence.map { "第 \($0) 幕 · " } ?? ""
        switch origin.kind {
        case .opening: return "开场白"
        case .currentInput: return "当前输入"
        case .player: return sequence + (origin.speaker ?? "玩家")
        case .assistant: return sequence + (origin.speaker ?? "回复")
        case .recursion:
            if let id = origin.parentID, let parent = records[id] {
                let title = StoryWorldBookSource.title(parent)
                let label = StoryWorldBookSource.label(parent, groups: groups)
                return "递归来源 · \(title) · \(label)"
            }
            return "递归来源 · 条目 \((origin.parentEntry ?? 0) + 1)"
        case .persona: return "玩家身份"
        case .description: return "角色描述"
        case .personality: return "角色性格"
        case .scenario: return "场景"
        case .depthPrompt: return "角色深度提示"
        case .creatorNotes: return "作者备注"
        }
    }

    private func keyword(_ origin: StoryWorldBook.MatchOrigin) -> String {
        guard let index = origin.keywordIndex else { return "原生正则" }
        let label = origin.isSecondary ? "辅助词" : "主词"
        let keys = origin.isSecondary ? (record?.triggers?.secondaryKeywords ?? []) : (record?.keywords ?? [])
        return "\(label) \(index + 1)" + (keys.indices.contains(index) ? " · \(keys[index])" : "")
    }

    private func highlightedSentence(_ origin: StoryWorldBook.MatchOrigin) -> Text {
        let sentence = origin.sentence
        guard let range = Range(origin.hitInSentence, in: sentence), !range.isEmpty else { return Text(sentence) }
        let hit = Text(String(sentence[range])).bold().foregroundColor(appearance.accent)
        return Text(String(sentence[..<range.lowerBound])) + hit + Text(String(sentence[range.upperBound...]))
    }
}
