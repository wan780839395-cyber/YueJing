import Foundation
import GRDB
import Testing
@testable import ReaderDomain

struct StoryLaunchTests {
    @Test func localStoryStartsFromImportedTextAndEPUBAndRestoresBothRoles() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let txt = f.root.appendingPathComponent("渡口.txt")
        let text = String(repeating: "月", count: 25_000)
        try (Data([0xef,0xbb,0xbf]) + Data(text.utf8)).write(to: txt)
        let a = try await f.install(txt).book
        let b = try await f.install(f.archive()).book
        let before = try await f.store.books()
        await #expect(throws: StoryLaunchError.self) {
            try await f.service.startStory(book: a, roleKind: .canon, roleName: "   ", premise: "")
        }
        let canon = try await f.service.startStory(book: a, roleKind: .canon, roleName: " 青岚 ", premise: "")
        let name = String(repeating: "阿渡", count: 40), premise = String(repeating: "送信人", count: 200)
        let original = try await f.service.startStory(book: b, roleKind: .original, roleName: name, premise: premise)
        #expect(canon.opening == String(text.prefix(1400)))
        #expect(StoryOpeningText.from(text: "版权页\n第一章 潮声\n来客到了。\n第二章 雾\n后文") == "第一章 潮声\n来客到了。")
        let nav = [EPUBNavigationItem(title: "版权", path: "front"),
                   EPUBNavigationItem(title: "第一章 潮声", path: "body", fragment: "ch1"),
                   EPUBNavigationItem(title: "第二章 雾", path: "body", fragment: "ch2")]
        let packed = EPUBPackage(sourceSHA256: "synthetic", title: "fixture", spine: ["front", "body"],
                                 navigation: nav, resources: [], textNodes: ["front": ["版权页"],
                                    "body": ["前言", "第一章 潮声", "来客到了。", "第二章 雾", "后文"]], coverPath: nil)
        #expect(try StoryOpeningText.from(package: packed) == "第一章 潮声\n来客到了。")
        #expect(canon.roleName == "青岚" && canon.roleKind == .canon && canon.bookID == a.id)
        #expect(original.opening.contains("First chapter") && !original.opening.contains("Second chapter"))
        #expect(original.roleKind == .original && original.roleName == name && original.premise == premise && original.bookID == b.id)
        #expect(canon.id != original.id)
        let first = try await f.store.playStoryTurn(sessionID: canon.id, expectedCount: 0, action: "我决定先听听动静。")
        #expect(first.sequence == 1 && first.action == "我决定先听听动静。" && !first.narration.isEmpty)
        await #expect(throws: (any Error).self) {
            try await f.store.playStoryTurn(sessionID: canon.id, expectedCount: 0, action: "重复点击")
        }
        let next = try await f.store.playStoryTurn(sessionID: canon.id, expectedCount: 1, action: "我上前询问。")
        #expect(next.sequence == 2 && first.id != next.id && first.narration != next.narration)
        let after = try await f.store.books(); #expect(after == before)
        let fresh = try LibraryStore(root: f.managed)
        let saved = try await fresh.storySessions()
        #expect(saved.count == 2 && saved.contains(canon) && saved.contains(original))
        let restored = try await fresh.storyTurns(sessionID: canon.id)
        let otherBranch = try await fresh.storyTurns(sessionID: original.id)
        #expect(restored == [first, next] && otherBranch.isEmpty)
        let sibling = try await f.service.startStory(book: a, roleKind: .canon, roleName: canon.roleName, premise: "")
        let kept = try await fresh.playStoryTurn(sessionID: sibling.id, expectedCount: 0, action: "驻足片刻")
        try await fresh.deleteStorySession(id: canon.id)
        try await fresh.deleteStorySession(id: canon.id)
        let reopened = try LibraryStore(root: f.managed)
        let remaining = try await reopened.storySessions()
        let keptTurns = try await reopened.storyTurns(sessionID: sibling.id)
        let remainingBooks = try await reopened.books()
        #expect(Set(remaining.map(\.id)) == Set([sibling.id, original.id]))
        #expect(keptTurns == [kept] && remainingBooks == before)
    }

    @Test func build44V13StorySurvivesV15MigrationAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("library.sqlite").path
        let opening = "第一章 河尺\n水退到第七道刻线时，堤下露出了一只铜环。"
        let book = LibraryBook(id: String(repeating: "c", count: 64), title: "石堤水记", encodingRaw: "UTF-8",
                               versionID: "river-v1", byteCount: opening.utf8.count, utf16Count: opening.utf16.count, addedAt: 44)
        let session = StorySession(id: UUID(), bookID: book.id, versionID: book.versionID, bookTitle: book.title,
                                   roleKind: .canon, roleName: "叶衡", premise: "守堤的记水员", opening: opening,
                                   presetID: nil, createdAt: Date(timeIntervalSinceReferenceDate: 44))
        let turns = [StoryTurn(id: UUID(), sequence: 1, action: "用篙尖挑起铜环。", narration: "篙尖下沉，环上系着一片湿木牌。"),
                     StoryTurn(id: UUID(), sequence: 2, action: "翻过木牌。", narration: "背面刻着两行字：\n雨后，量西岸。", modelName: "fixture-model")]

        // Build 44 (af5b6df) ended at v13. Write only columns its writer knew about.
        do {
            let old = try DatabaseQueue(path: path)
            try LibrarySchema.migrator().migrate(old, upTo: "v13-story-model-turns")
            try await old.write { db in
                try book.insert(db)
                try db.execute(sql: "INSERT INTO bookFormats(bookID, format) VALUES (?, 'txt')", arguments: [book.id])
                try db.execute(sql: """
                    INSERT INTO storySessions(id, bookID, versionID, bookTitle, roleKind, roleName, premise, opening, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [session.id.uuidString, book.id, book.versionID, book.title, session.roleKind.rawValue,
                                     session.roleName, session.premise, opening, session.createdAt.timeIntervalSinceReferenceDate])
                for turn in turns {
                    try db.execute(sql: """
                        INSERT INTO storyTurns(id, sessionID, sequence, action, narration, consequence) VALUES (?, ?, ?, ?, ?, ?)
                        """, arguments: [turn.id.uuidString, session.id.uuidString, turn.sequence, turn.action, turn.narration, "木牌已出水"])
                    if let model = turn.modelName {
                        try db.execute(sql: "INSERT INTO storyModelOrigins(turnID, modelName) VALUES (?, ?)", arguments: [turn.id.uuidString, model])
                    }
                }
            }
            try LibrarySchema.migrator().migrate(old, upTo: "v15-story-forks")
        }

        // First open performs the production migration; second open must restore the same saved rows.
        for _ in 0..<2 {
            let store = try LibraryStore(root: root)
            let books = try await store.books()
            let sessions = try await store.storySessions()
            let restored = try await store.storyTurns(sessionID: session.id)
            #expect(books == [book])
            #expect(sessions == [session])
            #expect(restored == turns)
        }
        let check = try DatabaseQueue(path: path)
        let applied = try await check.read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.contains("v14-story-memory"))
        #expect(applied.contains("v15-story-forks"))
        #expect(applied.contains("v19-remove-story-caps"))
        #expect(applied.contains("v20-immersive-opening"))
        let upgraded = try LibraryStore(root: root)
        for count in turns.count..<64 {
            _ = try await upgraded.playStoryTurn(sessionID: session.id, expectedCount: count, action: "继续")
        }
        let action = String(repeating: "继续", count: 1200)
        let next = try await upgraded.playStoryTurn(sessionID: session.id, expectedCount: 64, action: action)
        #expect(next.sequence == 65 && next.action == action)
        let fork = try await upgraded.forkStory(sessionID: session.id, after: 65, expectedCount: 65)
        let copied = try await upgraded.storyTurns(sessionID: fork.id)
        #expect(copied.count == 65 && copied.last?.action == action)
    }
}
