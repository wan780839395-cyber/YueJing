import Foundation
import GRDB

/// One consent covers a particular group of existing branch rows. No avatar,
/// owner UUID, or card file supplied by a script can choose the destination.
public struct StoryPluginWorldbookBinding: Sendable {
    public let message: String
    public let name: String
    let session: StorySession
    private let previous: String
    private let previousChat: String?
    private let explicitChat: String?
    private let localBooks: [String]
    private let legacyGroups: [String: String]
    private let target: [StoryWorldBookRecord]
    private let demoted: [StoryWorldBookRecord]

    public init(bridge: StoryTavernWorldbookBridge, session: StorySession, name: String,
                replacing previous: String) throws {
        guard bridge.sessionID == session.id, !session.isPlayerImpersonation,
              let speaker = session.speakerID, !name.isEmpty, name != previous,
              let slot = session.profile?.cast?.presentMembers.firstIndex(where: { $0.id == speaker }),
              !bridge.ambiguousNames.contains(name), bridge.chatBinding != name,
              let target = bridge.groups[name], !target.isEmpty else { throw StoryTurnError.invalidAction }
        let owner = StoryWorldBook.Owner.speaker(speaker)
        let transfer = target.first?.worldBookOwner == .session
        guard target.allSatisfy({ row in
            row.sessionID == session.id.uuidString && row.analysisHistory == nil && row.applies(to: session) &&
                (transfer ? row.worldBookOwner == .session && row.triggers?.sourceCard == nil : row.worldBookOwner == owner)
        }) else { throw StoryTurnError.invalidAction }
        let character = session.speakerCard?.sourceCharacterName ?? session.characterName
        let catalog = bridge.catalog(character: character)
        guard (catalog["character"]?.first ?? "") == previous else { throw StoryTurnError.staleCount }
        var demoted = [StoryWorldBookRecord]()
        for group in bridge.groups.keys.sorted() where group != name {
            for row in bridge.groups[group] ?? [] where row.worldBookOwner == owner && row.triggers?.hostPrimaryBook == true {
                guard !bridge.ambiguousNames.contains(group), row.analysisHistory == nil else { throw StoryTurnError.staleCount }
                demoted.append(row)
            }
        }
        self.session = session
        self.previous = previous
        self.name = name
        self.target = target
        self.demoted = demoted
        previousChat = catalog["chat"]?.first
        explicitChat = bridge.chatBinding
        localBooks = bridge.localBooks.sorted()
        legacyGroups = bridge.legacyGroups
        var lines = ["本局 \(session.bookTitle)", "出场成员 \(slot + 1) · \(session.characterName)", "新主书 \(name) · \(target.count) 条"]
        if !previous.isEmpty { lines.append("原主书 \(previous) 将继续作为附加书使用。") }
        if transfer {
            lines.append("整本书将从本局共用改为此讲者专属。其他成员不再匹配这些条目。已有条目计时会重置。")
            if previousChat == name {
                lines.append("这本书原为自动识别的聊天书。变更后聊天书将为\(catalog["chat"]?.dropFirst().first ?? "无")。")
            }
        } else {
            lines.append("这本书已属于此讲者。此操作只改变扩展读取的主书顺序。")
        }
        for row in target {
            let title = row.triggers?.label ?? ""
            lines.append("\(row.enabled ? "已启用" : "已停用") \(title)\n\(row.content)")
        }
        message = lines.joined(separator: "\n\n")
    }

    func apply(rows: [StoryWorldBookRecord], in db: Database) throws {
        try Task.checkCancellation()
        let id = session.id
        let current = try StoryWorldBookOwnership.session(id, in: db)
        guard let speaker = session.speakerID, current.speakerID == speaker,
              session.isSameCast(as: current) else { throw StoryTurnError.staleCount }
        // Compare complete live rows inside the writer. A partial visibility
        // projection, new same-name row or changed prior primary must not turn
        // an approval into a different scope transfer.
        func catalog(_ all: [StoryWorldBookRecord]) -> StoryTavernWorldbookBridge {
            StoryTavernWorldbookBridge(records: all.filter { $0.applies(to: current) }, sessionID: id,
                                      legacyGroups: legacyGroups, chatBinding: explicitChat, localBooks: localBooks)
        }
        let live = try Self(bridge: catalog(rows), session: current, name: name, replacing: previous)
        guard live.message.utf8.elementsEqual(message.utf8), live.target == target, live.demoted == demoted,
              live.explicitChat == explicitChat,
              live.previousChat == previousChat else { throw StoryTurnError.staleCount }
        for original in demoted {
            var row = original
            row.triggers?.hostPrimaryBook = nil
            try StoryWorldBookOwnership.save(row, replacing: original, in: id, db: db)
        }
        for original in target {
            var row = original
            var settings = row.triggers ?? .init()
            settings.assignOwner(.speaker(speaker))
            row.triggers = settings
            if row.groupName == nil && legacyGroups[row.id] != nil { row.groupName = name }
            try StoryWorldBookOwnership.save(row, replacing: original, in: id, db: db, asPrimary: true)
        }
        let updated = try LibraryStore.applicable(StoryWorldBookRecord.self, to: id, in: db)
        let character = current.speakerCard?.sourceCharacterName ?? current.characterName
        guard catalog(updated).catalog(character: character)["character"]?.first == name else {
            throw StoryTurnError.staleCount
        }
        try Task.checkCancellation()
    }
}

public extension LibraryService {
    func commitPluginWorldbookBinding(_ review: StoryPluginWorldbookBinding) async throws {
        let id = review.session.id
        guard activeStoryGenerations.insert(id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(id) }
        try await store.commitPluginWorldbookBinding(review)
    }
}
