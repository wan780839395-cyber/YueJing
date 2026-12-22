import Foundation
import Testing
@testable import ReaderDomain

struct StoryBookConnectionTests {
    private func start(_ f: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "书童", characterName: "船娘")
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "书童", premise: "一同赶路",
            profile: cast.applying(to: .init()), customOpening: "上船吧，{{user}}。", title: "过河")
    }

    private func text(_ f: EPUBLibraryFixture) async throws -> LibraryBook {
        let url = f.root.appendingPathComponent("source.txt")
        let content = "第一章 北边\n未选的前文。\n第二章 南边\n选中的😀正文。\n第三章 渡口\n未选的后文。"
        try (Data([0xef, 0xbb, 0xbf]) + Data(content.utf8)).write(to: url)
        return try await f.install(url).book
    }

    private func model() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline")
    }

    @Test func chapterAttachmentForksInPlaceInHistoryWithoutChangingSourceOrProgress() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await start(f)
        let book = try await text(f)
        let before = try await f.store.books()
        let chapter = try #require(try await f.service.storyOpeningChapters(for: book).first { $0.title == "第二章 南边" })
        let message = try await f.service.writeStoryMessage("我要过河。", kind: .user, session: session, after: nil)
        try await f.store.importStoryVariables(.init(sessionID: session.id, values: ["渡资": "4"]))
        let preview = try await f.service.previewStoryBookConnection(session: session, turns: [message], book: book, chapter: chapter)
        #expect(preview.excerpt == "第二章 南边\n选中的😀正文。")
        #expect(try await f.store.storySessions().count == 1)
        let branch = try await f.service.connectStoryBook(preview, pureTavern: false)
        defer { StoryDivergenceStore.clear(sessionID: branch.id) }
        #expect(branch.parentSessionID == session.id && branch.forkSequence == 1)
        #expect(!branch.isPureTavern && branch.bookID == book.id && branch.versionID == book.versionID)
        #expect(branch.opening == preview.excerpt && branch.displayOpening == session.displayOpening)
        #expect(branch.profile?.cast?.openingChapter == chapter && branch.speakerID == session.speakerID)
        let store = try LibraryStore(root: f.managed)
        let sessions = try await store.storySessions()
        #expect(sessions.first { $0.id == branch.id } == branch)
        #expect(sessions.first { $0.id == session.id } == session)
        #expect(try await store.storyTurns(sessionID: session.id) == [message])
        #expect(try await store.storyTurns(sessionID: branch.id).first?.action == message.action)
        #expect(try await store.exportStoryVariables(sessionID: branch.id).values["渡资"] == "4")
        #expect(try await store.storyWorldBookEntries(sessionID: branch.id).isEmpty)
        let draft = try await f.service.prepareStoryGeneration(session: branch, expectedCount: 1, action: "渡口", configuration: model())
        let context = draft.messages.map(\.content).joined()
        #expect(context.contains("选中的😀正文") && !context.contains("未选的后文") && !context.contains("未选的前文"))
        #expect(try await store.books() == before)
    }

    @Test func bookAndReferenceScopeSurviveChoosingOlderRepliesAndForkingEarlier() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await start(f)
        let book = try await f.install(f.archive()).book
        let chapter = try #require(try await f.service.storyOpeningChapters(for: book).first { $0.title == "Second" })
        let first = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "停船", configuration: model())
        let a = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "靠岸。" }
        let next = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "停船",
            configuration: model(), replacingLatestTurnID: a.id)
        let b = try await f.service.runConfirmedStoryGeneration(next) { _, _ in "下锚。" }
        let preview = try await f.service.previewStoryBookConnection(session: session, turns: [b], book: book, chapter: chapter)
        #expect(preview.excerpt.contains("Second chapter") && !preview.excerpt.contains("First chapter"))
        let branch = try await f.service.connectStoryBook(preview, pureTavern: false, references: .init(scope: .throughReading))
        defer { StoryDivergenceStore.clear(sessionID: branch.id) }
        let tip = try #require(try await f.store.storyTurns(sessionID: branch.id).last)
        let old = try await f.service.selectStoryReply(0, sessionID: branch.id, expected: tip)
        #expect(old.narration == a.narration)
        #expect(StoryDivergenceStore.load(sessionID: branch.id).references?.scope == .throughReading)
        let start = try await f.service.forkStory(sessionID: branch.id, after: 0, expectedCount: 1)
        defer { StoryDivergenceStore.clear(sessionID: start.id) }
        #expect(start.opening == preview.excerpt && start.bookID == book.id && !start.isPureTavern)
        #expect(start.profile?.cast?.openingChapter == chapter)
        #expect(StoryDivergenceStore.load(sessionID: start.id).references?.scope == .throughReading)
        #expect(try await f.store.storyTurns(sessionID: session.id) == [b])
    }

    @Test func staleChatAndForeignChapterNeverPublishABranch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await start(f)
        let book = try await text(f)
        let other = try await f.install(f.archive()).book
        let foreign = try #require(try await f.service.storyOpeningChapters(for: other).first)
        let message = try await f.service.writeStoryMessage("等船。", kind: .user, session: session, after: nil)
        await #expect(throws: LibraryError.self) {
            try await f.service.previewStoryBookConnection(session: session, turns: [message], book: book, chapter: foreign)
        }
        let preview = try await f.service.previewStoryBookConnection(session: session, turns: [message], book: book, chapter: nil)
        let edit = try await f.service.editStoryTurn(sessionID: session.id, turnID: message.id, action: "改走陆路。", narration: nil)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.connectStoryBook(preview, pureTavern: false)
        }
        #expect(try await f.store.storySessions() == [session])
        #expect(try await f.store.storyTurns(sessionID: session.id) == [edit])
    }

    @Test func pureTavernAttachmentTakesOnlyTheExplicitExcerptAndRetainsImportedMetadata() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = Data(#"""
        {"user_name":"我","character_name":"你","chat_metadata":{"foreign":{"keep":true}}}
        {"is_user":false,"name":"你","mes":"来。","swipes":["走。","来。"],"swipe_id":1}
        """#.utf8)
        let session = try await f.store.importStoryChat(StoryChatJSONL.inspect(source), title: "来去")
        let turns = try await f.store.storyTurns(sessionID: session.id)
        let book = try await text(f)
        let preview = try await f.service.previewStoryBookConnection(session: session, turns: turns, book: book, chapter: nil)
        let connected = try await f.service.connectStoryBook(preview, pureTavern: true, references: .init(scope: .unrestricted))
        defer { StoryDivergenceStore.clear(sessionID: connected.id) }
        #expect(connected.isPureTavern && connected.opening == preview.excerpt)
        #expect(StoryDivergenceStore.load(sessionID: connected.id).references?.scope == .openingOnly)
        let exported = try StoryChatJSONL.inspect(try await f.store.exportStoryChat(sessionID: connected.id))
        #expect(exported.metadataKeys.contains("foreign") && exported.alternateCount == 1)
        let earlier = try await f.service.forkStory(sessionID: connected.id, after: 0, expectedCount: 1)
        defer { StoryDivergenceStore.clear(sessionID: earlier.id) }
        #expect(StoryDivergenceStore.load(sessionID: earlier.id).references?.scope == .openingOnly)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.previewStoryBookConnection(session: connected, turns: [], book: book, chapter: nil)
        }
    }

    @Test func txtReferenceScopeStopsAtTheSavedByteWithinAChapter() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let original = try await start(f)
        let url = f.root.appendingPathComponent("scope.txt")
        let first = "第一章 北面\r\nDawn 尚未预览。\r\n"
        let second = "第二章 南面\r\nOrion 已经过桥。\r\n"
        let known = "Copper 😀e\u{301}已读。"
        let rest = "Silk 尚未读到。\r\n第三章 渡口\r\nBeacon 明确选择的原文。"
        let text = first + second + known + rest
        try (Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)).write(to: url)
        let book = try await f.install(url).book
        let chapter = try #require(try await f.service.storyOpeningChapters(for: book).first { $0.title == "第三章 渡口" })
        let preview = try await f.service.previewStoryBookConnection(session: original, turns: [], book: book, chapter: chapter)
        let branch = try await f.service.connectStoryBook(preview, pureTavern: false, references: .init(scope: .throughReading))
        defer { StoryDivergenceStore.clear(sessionID: branch.id) }
        func scan(_ scope: StoryReferenceScope) async throws -> [StoryBookSnippet] {
            try await f.service.storyBookSnippets(for: branch, keywords: ["Dawn", "Orion", "Copper", "Silk", "Beacon"],
                                                  settings: .init(scope: scope, excerptCount: nil))
        }
        func save(_ bytes: Int) async throws {
            let reading = try await f.store.beginReading(bookID: book.id, versionID: book.versionID)
            let anchor = ReadingAnchor(bookID: book.id, versionID: book.versionID, rawByteOffset: 3 + bytes)
            try await f.store.finishReading(session: reading.session, anchor: anchor, sequence: 1)
        }
        #expect(try await scan(.throughReading).isEmpty)
        let before = try await scan(.guarded)
        #expect(before.contains { $0.text.contains("Dawn") && $0.spoilerGuard })
        let explicit = try #require(before.first { $0.text.contains("Beacon") })
        #expect(!explicit.spoilerGuard && explicit.source?.nearbyText == explicit.text)
        let initial = try await f.service.prepareStoryGeneration(session: branch, expectedCount: 0,
                                                                  action: "Dawn", configuration: model())
        let context = initial.messages.map(\.content).joined()
        #expect(context.contains("Beacon") && !context.contains("尚未预览"))

        try await save(first.utf8.count)
        #expect(try await scan(.throughReading).map(\.text) == ["Dawn 尚未预览。"])
        let start = try await scan(.guarded)
        #expect(start.contains { $0.text.contains("Orion") && $0.spoilerGuard })
        try await save((first + second + known).utf8.count)
        let visible = try await scan(.throughReading)
        #expect(visible.map(\.text) == ["Dawn 尚未预览。", "Orion 已经过桥。", known])
        #expect(visible.allSatisfy { !$0.spoilerGuard && $0.source?.nearbyText.contains("Silk") == false })
        let guarded = try await scan(.guarded)
        #expect(guarded.contains { $0.text.contains("Orion") && !$0.spoilerGuard })
        #expect(guarded.contains { $0.text.contains("Copper") && $0.text.contains("Silk") && $0.spoilerGuard })
        #expect(try await scan(.unrestricted).contains { $0.text.contains("Silk") && !$0.spoilerGuard })
        #expect(try await scan(.openingOnly).isEmpty)

        // An unusable byte offset inside the emoji cannot authorize even a preceding paragraph.
        try await save((first + second + "Copper ").utf8.count + 1)
        #expect(try await scan(.throughReading).isEmpty)
        #expect(try await scan(.guarded).contains { $0.text.contains("Dawn") && $0.spoilerGuard })
    }

    @Test func epubReferenceScopeStopsInsideTheSavedNode() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let original = try await start(f)
        let book = try await f.install(f.archive()).book
        let preview = try await f.service.previewStoryBookConnection(session: original, turns: [], book: book, chapter: nil)
        let branch = try await f.service.connectStoryBook(preview, pureTavern: false, references: .init(scope: .throughReading))
        defer { StoryDivergenceStore.clear(sessionID: branch.id) }
        func scan(_ scope: StoryReferenceScope, _ words: [String]) async throws -> [StoryBookSnippet] {
            try await f.service.storyBookSnippets(for: branch, keywords: words, settings: .init(scope: scope, excerptCount: nil))
        }
        func save(_ position: EPUBReadingPosition) async throws {
            let reader = try await f.service.openEPUB(id: book.id)
            let token = try await reader.beginNavigation(path: position.path)
            #expect(try await reader.markReady(token))
            try await reader.close(position: position, sequence: 1, token: token, preferences: reader.preferences)
        }
        #expect(try await scan(.throughReading, ["First", "Second"]).isEmpty)
        #expect(try await scan(.guarded, ["Second"]).first?.spoilerGuard == true)
        let package = try await f.store.storedEPUBSnapshot(bookID: book.id).package
        let path = "OPS/two.xhtml"
        let nodes = try #require(try package.nodes(at: path))
        let heading = try #require(nodes.firstIndex(of: "Second chapter"))
        let paragraph = try #require(nodes.firstIndex(where: { $0.contains("A😀") }))
        try await save(.init(bookID: book.id, versionID: book.versionID, path: path, node: 0, utf16Offset: 0))
        #expect(try await scan(.throughReading, ["First", "Second"]).map(\.text) == ["First chapter"])
        #expect(try await scan(.guarded, ["Second"]).first?.spoilerGuard == true)
        try await save(.init(bookID: book.id, versionID: book.versionID, path: path,
                             node: heading, utf16Offset: "Second".utf16.count))
        let clipped = try #require(try await scan(.throughReading, ["Second"]).first)
        #expect(clipped.text == "Second" && clipped.source?.nearbyText.contains("chapter") == false)
        #expect(try await scan(.guarded, ["Second"]).first?.spoilerGuard == true)
        let fragment = "A😀e\u{301}"
        let position = EPUBReadingPosition(bookID: book.id, versionID: book.versionID, path: path, node: paragraph,
                                           utf16Offset: fragment.utf16.count)
        try await save(position)
        let matches = try await scan(.throughReading, ["Second", "A😀"])
        let tail = try #require(matches.first { $0.source?.spineIndex == 1 && $0.text.contains("A😀") })
        #expect(tail.text == fragment && tail.source?.nearbyText.contains("tail") == false)
        let offset = nodes.prefix(paragraph).reduce(0) { $0 + $1.utf16.count + 1 }
        #expect(tail.source?.utf16Offset == offset)
        #expect(try await scan(.guarded, ["Second"]).first?.spoilerGuard == false)
        #expect(try await f.store.storyReadingEPUBPosition(in: package) == position)
    }
}
