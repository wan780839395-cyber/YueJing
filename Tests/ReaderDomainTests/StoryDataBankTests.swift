import Foundation
import Testing
@testable import ReaderDomain

struct StoryDataBankTests {
    private func room(_ f: EPUBLibraryFixture, source: String? = nil) async throws -> StorySession {
        var first = StoryCastMember(name: "小灯")
        first.card.sourceID = source
        var cast = StoryCast(playerName: "来客")
        cast.add(first)
        cast.add(StoryCastMember(name: "小鱼"))
        cast.speakerMode = .natural
        cast.isPureTavern = true
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "来客", premise: "",
                                              profile: cast.applying(to: .init()))
    }

    private func config() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline")
    }

    @Test func blockCutsPreserveEveryByteAndEveryUTF16Coordinate() throws {
        let text = "一行\r\n甲👨‍👩‍👧‍👧在门口。e\u{301}🇨🇳\n\n\n夜雨"
        for size in [1, 2, 4, 13, Int.max] {
            var joined = "", index = 0
            try StoryDataBankText.split(text, size: size) { number, offset, block in
                index += 1
                #expect(number == index && offset == joined.utf16.count && !block.isEmpty)
                #expect(block.count <= size)
                joined += block
            }
            #expect(joined.utf8.elementsEqual(text.utf8))
        }
        #expect(throws: StoryDataBankError.self) { try StoryDataBankText.split("a", size: 0) { _, _, _ in } }
        #expect(try StoryDataBankSource.decode(Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)) == text)
        let utf16 = Data([0xff, 0xfe]) + (try #require(text.data(using: .utf16LittleEndian)))
        #expect(try StoryDataBankSource.decode(utf16) == text)
        #expect(throws: StoryDataBankError.self) { try StoryDataBankSource.decode(Data([0, 64, 1])) }
    }

    @Test func documentsBelongToChatStableCardOrAllAndNeverToASameName() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try await room(f, source: "card-a")
        let sibling = try await room(f, source: "card-a")
        let unrelated = try await room(f, source: "card-b")
        let shared = try await f.store.saveStoryDocument("共享", title: "通用", mode: .always, scope: .global, for: source)
        let bound = try await f.store.saveStoryDocument("独白", title: "讲者", mode: .always, scope: .character, for: source)
        let local = try await f.store.saveStoryDocument("秘闻", title: "本局", mode: .always, scope: .chat, for: source)
        let other = source.selectingSpeaker(for: "@小鱼", turns: [])
        #expect(other.speakerID != source.speakerID)
        #expect(try await f.store.storyDataBank(for: source).items == [shared, bound, local])
        #expect(try await f.store.storyDataBank(for: sibling).items == [shared, bound])
        #expect(try await f.store.storyDataBank(for: unrelated).items == [shared])
        #expect(try await f.store.storyDataBank(for: other).items == [shared, local])
        let impersonating = source.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(try await f.store.storyDataBank(for: impersonating).items == [shared, local])
        await #expect(throws: StoryDataBankError.self) { try await f.store.storyDocumentText(bound, for: unrelated) }
        await #expect(throws: StoryDataBankError.self) { try await f.store.removeStoryDocument(local, for: sibling) }
        let own = try await f.store.saveStoryDocument("私下", title: "同名", mode: .always, scope: .character, for: other)
        #expect(try await f.store.storyDataBank(for: other).items.last == own)
        let twin = sibling.selectingSpeaker(for: "@小鱼", turns: [])
        #expect(try await f.store.storyDataBank(for: twin).items == [shared])
    }

    @Test func excerptsAreSelectedAcrossDocumentsThenRestoredToSourceOrder() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        let text = "银铃留在窗边。\n一面白墙。\n银铃。"
        let owner = try await f.store.saveStoryDocument(text, title: "铃铛", mode: .related,
                                                        scope: .chat, blockSize: 8, for: session)
        try await f.store.saveStoryDocument("银铃。", title: "停用", mode: .off, scope: .global, for: session)
        try await f.store.setStoryDocumentCount(1, for: session)
        let single = try await f.store.storyDocumentMatches(for: session, query: "银铃")
        #expect(single.excerpts.count == 1 && single.excerpts.first?.number == 3)
        try await f.store.setStoryDocumentCount(nil, for: session)
        let all = try await f.store.storyDocumentMatches(for: session, query: "银铃")
        #expect(all.excerpts.map(\.number) == [1, 3])
        #expect(all.excerpts.allSatisfy { $0.item == owner })
        #expect(try await f.store.storyDocumentText(owner, for: session).utf8.elementsEqual(text.utf8))
        #expect(try await f.store.storyDocumentMatches(for: session, query: "遥远高山").excerpts.isEmpty)
    }

    @Test func childEditsNeverChangeParentDocumentAndStaleEditsCannotRestoreIt() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let parent = try await room(f)
        let original = try await f.store.saveStoryDocument("桥上", title: "地点", mode: .always, scope: .chat, for: parent)
        try await f.store.setStoryDocumentCount(nil, for: parent)
        let branch = try await f.service.forkStory(sessionID: parent.id, after: 0, expectedCount: 0)
        let snapshot = try await f.store.storyDataBank(for: branch)
        let child = try #require(snapshot.items.first)
        #expect(child.digest == original.digest && child.id != original.id && snapshot.relatedCount == nil)
        let revision = try await f.store.saveStoryDocument("桥下", title: "地点", mode: .always, scope: .chat,
                                                           replacing: child, for: branch)
        await #expect(throws: StoryDataBankError.self) { try await f.store.removeStoryDocument(child, for: branch) }
        let fresh = try LibraryStore(root: f.managed)
        #expect(try await fresh.storyDocumentText(original, for: parent) == "桥上")
        #expect(try await fresh.storyDocumentText(revision, for: branch) == "桥下")
        try await fresh.removeStoryDocument(original, for: parent)
        #expect(try await fresh.storyDocumentText(revision, for: branch) == "桥下")
    }

    @Test func attachmentIsLiteralInPureChatAndRevokedPreviewCannotSend() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        let item = try await f.store.saveStoryDocument("银铃 {{setvar::leak::1}}", title: "旧物", mode: .always,
                                                       scope: .chat, for: session)
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "举起银铃",
                                                               configuration: config())
        #expect(draft.documentExcerpts.map(\.item) == [item])
        #expect(draft.messages.contains { $0.sources.contains(.attachment("旧物")) && $0.content.contains("{{setvar::leak::1}}") })
        try await f.store.removeStoryDocument(item, for: session)
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
                Issue.record("An attachment removed after review cannot be sent")
                return "unexpected"
            }
        }
        #expect(try await f.store.storyTurns(sessionID: session.id).isEmpty)
    }

    @Test func boundaryTermsMustBeContiguousAndBelongToTheSameDocument() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        for document in ["门外有银", "铃响", "银。铃"] {
            try await f.store.saveStoryDocument(document, title: "其他", mode: .related, scope: .chat, blockSize: 1, for: session)
        }
        #expect(try await f.store.storyDocumentMatches(for: session, query: "银铃").excerpts.isEmpty)
        let item = try await f.store.saveStoryDocument("🌧银铃。Gate", title: "约定", mode: .related,
                                                       scope: .chat, blockSize: 1, for: session)
        let matches = try await f.store.storyDocumentMatches(for: session, query: "找银铃")
        #expect(matches.excerpts.count == 1)
        let joined = try #require(matches.excerpts.first)
        #expect(joined.item == item && joined.text == "银铃" && joined.startUTF16 == 2)
        #expect(joined.number == 2 && joined.lastNumber == 3)
        let latin = try await f.store.storyDocumentMatches(for: session, query: "gate")
        #expect(latin.excerpts.map(\.text) == ["Gate"])
        let single = try await f.store.storyDocumentMatches(for: session, query: "铃？")
        #expect(single.excerpts.contains { $0.item == item && $0.text == "铃" })
    }
}
