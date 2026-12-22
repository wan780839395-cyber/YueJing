import Foundation
import GRDB

/// A whole-book confirmation is bound to the actual branch rows and any
/// explicit chat binding. A plugin supplies only the name, never the row IDs.
public struct StoryPluginWorldbookDeletion: Sendable {
    public let name: String
    public let message: String
    let session: StorySession
    private let target: [StoryWorldBookRecord]
    private let binding: String?
    private let localBooks: Set<String>
    private let legacyGroups: [String: String]

    public init(bridge: StoryTavernWorldbookBridge, session: StorySession, name: String) throws {
        guard bridge.sessionID == session.id, !session.isPlayerImpersonation,
              !name.isEmpty, !bridge.ambiguousNames.contains(name), let rows = bridge.groups[name],
              !rows.isEmpty || bridge.chatBinding == name || bridge.localBooks.contains(name),
              rows.allSatisfy({ row in
                  row.sessionID == session.id.uuidString && row.worldBookOwner == .session &&
                      row.triggers?.sourceCard == nil && row.analysisHistory == nil && row.applies(to: session)
              }) else { throw StoryTurnError.invalidAction }
        self.session = session
        self.name = name
        target = rows.sorted { $0.id < $1.id }
        binding = bridge.chatBinding
        localBooks = bridge.localBooks
        legacyGroups = bridge.legacyGroups
        let chats = bridge.catalog(character: session.characterName)["chat"] ?? []
        var lines = ["本局 \(session.bookTitle) · \(session.characterName)", "世界书 \(name) · \(rows.count) 条"]
        if chats.first == name {
            lines.append("删除后本局聊天世界书将为\(chats.dropFirst().first ?? "无")。")
        }
        for row in target {
            lines.append("\(row.enabled ? "已启用" : "已停用") \(row.triggers?.label ?? "")\n\(row.content)")
        }
        message = lines.joined(separator: "\n\n")
    }

    func commit(in queue: DatabaseQueue, directory: URL?) throws {
        typealias State = StoryTavernScriptState
        let id = session.id
        try State.fileLock.withLock {
            try Task.checkCancellation()
            let path = State.file(id, directory: directory)
            let original = FileManager.default.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
            var state = [String: [String: Any]]()
            if let original {
                guard let fields = try JSONSerialization.jsonObject(with: original) as? [String: [String: Any]] else {
                    throw StoryTurnError.storage
                }
                state = fields
            }
            let chat = state[State.chatBookKey]?["name"] as? String
            let names = state[State.localBookKey]?["names"] as? [String] ?? []
            guard chat == binding, Set(names) == localBooks else { throw StoryTurnError.staleCount }
            if chat == name { state.removeValue(forKey: State.chatBookKey) }
            if localBooks.contains(name) { state[State.localBookKey]?["names"] = names.filter { $0 != name } }
            let replacement = chat == name || localBooks.contains(name)
                ? try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) : nil
            // Publish the binding only after every row passed the live check.
            // A file error rolls back the SQL transaction. If the SQL commit
            // fails after the atomic file swap, restore the exact prior bytes.
            do {
                try queue.write { db in
                    let current = try StoryWorldBookOwnership.session(id, in: db)
                    guard current.speakerID == session.speakerID, current.isSameCast(as: session) else {
                        throw StoryTurnError.staleCount
                    }
                    let rows = try LibraryStore.applicable(StoryWorldBookRecord.self, to: id, in: db)
                    let bridge = StoryTavernWorldbookBridge(
                        records: rows.filter { $0.applies(to: current) }, sessionID: id, legacyGroups: legacyGroups,
                        chatBinding: chat, localBooks: names
                    )
                    let live = try Self(bridge: bridge, session: current, name: name)
                    guard live.target == target, live.message.utf8.elementsEqual(message.utf8) else {
                        throw StoryTurnError.staleCount
                    }
                    for row in target {
                        try Task.checkCancellation()
                        guard try StoryWorldBookRecord.deleteOne(db, key: row.id) else { throw StoryTurnError.staleCount }
                    }
                    try Task.checkCancellation()
                    if let replacement { try replacement.write(to: path, options: .atomic) }
                }
            } catch {
                if let replacement, let original, (try? Data(contentsOf: path)) == replacement {
                    try original.write(to: path, options: .atomic)
                }
                throw error
            }
        }
    }
}

public extension LibraryService {
    func commitPluginWorldbookDeletion(_ review: StoryPluginWorldbookDeletion) async throws {
        let id = review.session.id
        guard activeStoryGenerations.insert(id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(id) }
        try await store.commitPluginWorldbookDeletion(review)
    }
}
