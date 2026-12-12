import Foundation
import GRDB

enum StoryDataBankRows {
    private static let linkSQL = """
        SELECT l.id,l.version,l.sessionID,l.cardKey,l.title,l.mode,l.digest,f.length,f.target
        FROM storyDataBankLinks l JOIN storyDataBankFiles f ON l.digest=f.digest
        WHERE (l.sessionID IS NULL OR l.sessionID=?) AND (l.cardKey IS NULL OR l.cardKey=?)
        ORDER BY l.rowid
        """
    private static let blocksSQL = """
        SELECT number,startUTF16,content FROM storyDataBankBlocks WHERE digest=? ORDER BY number
        """
    private static let insertSQL = """
        INSERT INTO storyDataBankLinks(id,version,sessionID,cardKey,title,mode,digest) VALUES(?,?,?,?,?,?,?)
        """

    static func snapshot(for session: StorySession, in db: Database) throws -> StoryDataBankSnapshot {
        let owner = try StoryWorldBookOwnership.session(session.id, in: db)
        guard session.isSameCast(as: owner) else { throw StoryDataBankError.changed }
        let key = StoryDataBankItem.speakerKey(session)
        let items = try Row.fetchAll(db, sql: linkSQL, arguments: [session.id.uuidString, key]).map { row -> StoryDataBankItem in
            let sessionKey: String? = row["sessionID"]
            guard let id = UUID(uuidString: row["id"]), let version = UUID(uuidString: row["version"]),
                  let mode = StoryDataBankMode(rawValue: row["mode"]) else { throw StoryTurnError.storage }
            return .init(id: id, version: version, sessionID: sessionKey == nil ? nil : session.id,
                         cardKey: row["cardKey"], digest: row["digest"], title: row["title"], mode: mode,
                         lengthUTF16: row["length"], blockSize: row["target"])
        }
        let preferences = try Row.fetchOne(db, sql: "SELECT relatedCount FROM storyDataBankPreferences WHERE sessionID=?",
                                           arguments: [session.id.uuidString])
        let count: Int?
        if let preferences { count = preferences["relatedCount"] } else { count = 3 }
        let label = key.map { $0.hasPrefix("card:") ? "同一原卡 · \(session.characterName)" : "仅本局成员 · \(session.characterName)" }
        return .init(items: items, relatedCount: count, speakerScope: label)
    }

    static func setCount(_ count: Int?, for session: StorySession, in db: Database) throws {
        if let count, count <= 0 { throw StoryDataBankError.invalidSize }
        _ = try snapshot(for: session, in: db)
        try db.execute(sql: """
            INSERT INTO storyDataBankPreferences(sessionID,relatedCount) VALUES(?,?)
            ON CONFLICT(sessionID) DO UPDATE SET relatedCount=excluded.relatedCount
            """, arguments: [session.id.uuidString, count])
    }

    static func save(_ text: String, title: String, mode: StoryDataBankMode, scope: StoryDataBankScope,
                     blockSize: Int, expected: StoryDataBankItem?, for session: StorySession, in db: Database) throws -> StoryDataBankItem {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0), !text.utf8.contains(0), text.contains(where: { !$0.isWhitespace })
        else { throw StoryDataBankError.invalidText }
        guard blockSize > 0 else { throw StoryDataBankError.invalidSize }
        let snapshot = try snapshot(for: session, in: db)
        if let expected, !snapshot.items.contains(expected) { throw StoryDataBankError.changed }
        let key = scope == .character ? StoryDataBankItem.speakerKey(session) : nil
        if scope == .character, key == nil { throw StoryDataBankError.missing }
        let local = scope == .chat || key?.hasPrefix("member:") == true
        let sessionID = local ? session.id : nil
        let digest = StoryDataBankText.digest(text, size: blockSize)
        let id = expected?.id ?? UUID(), version = UUID()
        try Task.checkCancellation()
        try db.execute(sql: """
            INSERT INTO storyDataBankFiles(digest,length,target) VALUES(?,?,?) ON CONFLICT(digest) DO NOTHING
            """, arguments: [digest, text.utf16.count, blockSize])
        if db.changesCount == 1 {
            let insert = try db.makeStatement(sql: """
                INSERT INTO storyDataBankBlocks(digest,number,startUTF16,content) VALUES(?,?,?,?)
                """)
            try StoryDataBankText.split(text, size: blockSize) { number, offset, part in
                try insert.execute(arguments: [digest, number, offset, part])
            }
        }
        if let expected {
            try db.execute(sql: """
                UPDATE storyDataBankLinks SET version=?,sessionID=?,cardKey=?,title=?,mode=?,digest=?
                WHERE id=? AND version=?
                """, arguments: [version.uuidString, sessionID?.uuidString, key, trimmed, mode.rawValue,
                                 digest, id.uuidString, expected.version.uuidString])
            guard db.changesCount == 1 else { throw StoryDataBankError.changed }
        } else {
            try db.execute(sql: insertSQL, arguments: [id.uuidString, version.uuidString, sessionID?.uuidString,
                                                      key, trimmed, mode.rawValue, digest])
        }
        try Task.checkCancellation()
        return .init(id: id, version: version, sessionID: sessionID, cardKey: key, digest: digest,
                     title: trimmed, mode: mode, lengthUTF16: text.utf16.count, blockSize: blockSize)
    }

    static func remove(_ item: StoryDataBankItem, for session: StorySession, in db: Database) throws {
        guard try snapshot(for: session, in: db).items.contains(item) else { throw StoryDataBankError.changed }
        try db.execute(sql: "DELETE FROM storyDataBankLinks WHERE id=? AND version=?",
                       arguments: [item.id.uuidString, item.version.uuidString])
        guard db.changesCount == 1 else { throw StoryDataBankError.changed }
    }

    /// Shared card and global documents retain their scope. A branch owns a new
    /// link for each current chat document; later edits use copy-on-write.
    static func copyLinks(from source: UUID, to destination: UUID, in db: Database) throws {
        let local = try Row.fetchAll(db, sql: """
            SELECT cardKey,title,mode,digest FROM storyDataBankLinks WHERE sessionID=? ORDER BY rowid
            """, arguments: [source.uuidString])
        for row in local {
            try Task.checkCancellation()
            let key: String? = row["cardKey"], title: String = row["title"]
            let mode: String = row["mode"], digest: String = row["digest"]
            try db.execute(sql: insertSQL, arguments: [UUID().uuidString, UUID().uuidString, destination.uuidString,
                                                      key, title, mode, digest])
        }
        try db.execute(sql: """
            INSERT INTO storyDataBankPreferences(sessionID,relatedCount)
            SELECT ?,relatedCount FROM storyDataBankPreferences WHERE sessionID=?
            """, arguments: [destination.uuidString, source.uuidString])
    }

    static func read(_ item: StoryDataBankItem, in db: Database) throws -> String {
        var text = ""
        var offset = 0, number = 1
        let cursor = try Row.fetchCursor(db, sql: blocksSQL, arguments: [item.digest])
        while let block = try cursor.next() {
            try Task.checkCancellation()
            guard (block["startUTF16"] as Int) == offset, (block["number"] as Int) == number else {
                throw StoryTurnError.storage
            }
            let part: String = block["content"]
            text += part
            offset += part.utf16.count
            number += 1
        }
        guard offset == item.lengthUTF16, StoryDataBankText.digest(text, size: item.blockSize) == item.digest else {
            throw StoryTurnError.storage
        }
        return text
    }

    static func select(_ snapshot: StoryDataBankSnapshot, query: String, in db: Database) throws -> [StoryDataBankExcerpt] {
        var search = StoryDocumentSearch(query: query, limit: snapshot.relatedCount)
        var full: [StoryDataBankExcerpt] = []
        for item in snapshot.active {
            try Task.checkCancellation()
            if item.mode == .always {
                full.append(.init(item: item, number: 1, startUTF16: 0, text: try read(item, in: db)))
                continue
            }
            if query.isEmpty { continue }
            let blocks = try Row.fetchCursor(db, sql: blocksSQL, arguments: [item.digest])
            while let block = try blocks.next() {
                try Task.checkCancellation()
                search.consider(.init(item: item, number: block["number"], startUTF16: block["startUTF16"], text: block["content"]))
            }
        }
        let groups = Dictionary(grouping: full + search.excerpts, by: { $0.item.id })
        return snapshot.items.flatMap { item in (groups[item.id] ?? []).sorted { $0.number < $1.number } }
    }
}
