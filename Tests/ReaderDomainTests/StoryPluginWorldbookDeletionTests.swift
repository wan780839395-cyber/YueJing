import Foundation
import Testing
@testable import ReaderDomain

struct StoryPluginWorldbookDeletionTests {
    private typealias Review = StoryPluginWorldbookDeletion
    private typealias Bridge = StoryTavernWorldbookBridge
    private typealias State = StoryTavernScriptState

    private func branch(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "Reader", characterName: "Speaker", isPureTavern: true)
        return try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Reader",
                                                     premise: "", profile: cast.applying(to: .init()), title: "Room")
    }

    private func installBindings(_ session: StorySession, in root: URL, name: String) throws -> URL {
        let path = State.file(session.id, directory: root)
        let data = try JSONSerialization.data(withJSONObject: [
            State.chatBookKey: ["name": name],
            State.localBookKey: ["names": ["Notebook", "Empty", "Keep"]],
            "unrelated": ["key": ["one", "two"]]
        ] as [String: Any])
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
        return path
    }

    @Test func wholeBookReviewRejectsForeignOwnersAndOverlappingNames() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let owner = try #require(session.speakerID)
        let persona = try #require(session.profile?.cast?.personaID)
        let first = StoryWorldBookRecord(sessionID: session.id, content: "local", groupName: "Mixed")
        let global = StoryWorldBookRecord(content: "global", groupName: "Mixed")
        let other = StoryWorldBookRecord(sessionID: UUID(), content: "elsewhere", groupName: "Other")
        var legacy = StoryWorldBookRecord(sessionID: session.id, content: "legacy", groupName: "Legacy")
        var settings = StoryWorldBook.Triggers()
        settings.sourceCard = "Old"
        legacy.triggers = settings
        var records = [first, global, other, legacy]
        let owners: [StoryWorldBook.Owner] = [.speaker(owner), .persona(persona), .card("bound")]
        for (index, scope) in owners.enumerated() {
            var row = StoryWorldBookRecord(sessionID: session.id, content: "protected", groupName: "Owned \(index)")
            var triggers = StoryWorldBook.Triggers()
            triggers.assignOwner(scope)
            row.triggers = triggers
            records.append(row)
        }
        let bridge = Bridge(records: records, sessionID: session.id)
        for name in ["Mixed", "Mixed [本局]", "Mixed [全局]", "Other", "Legacy", "Owned 0", "Owned 1", "Owned 2"] {
            #expect(throws: StoryTurnError.self) { try Review(bridge: bridge, session: session, name: name) }
        }
        let foreign = Bridge(records: [], sessionID: UUID(), localBooks: ["Empty"])
        #expect(throws: StoryTurnError.self) { try Review(bridge: foreign, session: session, name: "Empty") }
        let imported = StoryTavernRemoteInstaller.rewriteHostImports(
            in: #"import {shouldWIAddPrompt as due, metadata_keys} from "/scripts/authors-note.js";"#
        )
        #expect(imported.contains("let due = window.__stAuthorsNoteModule.shouldWIAddPrompt;"))
        #expect(imported.contains("window.__yjWatchHostValue?.('shouldWIAddPrompt'"))
        #expect(imported.contains("const {metadata_keys} = window.__stAuthorsNoteModule;"))
    }

    @Test func deletingBoundAndEmptyBooksPreservesOtherState() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let other = try await branch(fixture)
        let first = StoryWorldBookRecord(sessionID: session.id, content: "first", groupName: "Notebook")
        let hidden = StoryWorldBookRecord(sessionID: session.id, content: "disabled", enabled: false, groupName: "Notebook")
        let kept = StoryWorldBookRecord(sessionID: session.id, content: "keep", groupName: "Keep")
        let foreign = StoryWorldBookRecord(sessionID: other.id, content: "other", groupName: "Notebook")
        let global = StoryWorldBookRecord(content: "global", groupName: "Shared")
        for row in [first, hidden, kept, foreign, global] { try await fixture.store.saveStoryWorldBookEntry(row) }
        let file = try installBindings(session, in: fixture.root, name: "Notebook")
        let otherFile = try installBindings(other, in: fixture.root, name: "Notebook")
        let otherData = try Data(contentsOf: otherFile)
        let bridge = Bridge(records: [first, hidden, kept, global], sessionID: session.id,
                            chatBinding: "Notebook", localBooks: ["Notebook", "Empty", "Keep"])
        let review = try Review(bridge: bridge, session: session, name: "Notebook")
        #expect(review.message.contains("first") && review.message.contains("disabled"))
        #expect(!review.message.contains("global") && !review.message.contains("keep"))
        try await fixture.store.commitPluginWorldbookDeletion(review, scriptDirectory: fixture.root)
        let saved = State.load(session.id, directory: fixture.root)
        #expect(saved[State.chatBookKey] == nil)
        #expect(saved[State.localBookKey]?["names"] as? [String] == ["Empty", "Keep"])
        #expect(saved["unrelated"]?["key"] as? [String] == ["one", "two"])
        let rows = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(rows.contains(kept) && rows.contains(global) && !rows.contains(first) && !rows.contains(hidden))
        let foreignRows = try await fixture.store.storyWorldBookEntries(sessionID: other.id)
        #expect(foreignRows.contains(foreign))
        let local = Bridge(records: rows, sessionID: session.id, localBooks: ["Empty", "Keep"])
        let empty = try Review(bridge: local, session: session, name: "Empty")
        try await fixture.store.commitPluginWorldbookDeletion(empty, scriptDirectory: fixture.root)
        let data = try Data(contentsOf: file)
        let remaining = State.load(session.id, directory: fixture.root)
        #expect(remaining[State.localBookKey]?["names"] as? [String] == ["Keep"])
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.commitPluginWorldbookDeletion(empty, scriptDirectory: fixture.root)
        }
        #expect(try Data(contentsOf: file) == data)
        #expect(try Data(contentsOf: otherFile) == otherData)
    }

    @Test func reviewCannotDeleteAddedOrChangedRows() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let row = StoryWorldBookRecord(sessionID: session.id, content: "original", groupName: "Notebook")
        let extra = StoryWorldBookRecord(sessionID: session.id, content: "later", groupName: "Notebook")
        try await fixture.store.saveStoryWorldBookEntry(row)
        let bridge = Bridge(records: [row], sessionID: session.id, chatBinding: "Notebook",
                            localBooks: ["Notebook", "Empty", "Keep"])
        let review = try Review(bridge: bridge, session: session, name: "Notebook")
        let file = try installBindings(session, in: fixture.root, name: "Keep")
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.commitPluginWorldbookDeletion(review, scriptDirectory: fixture.root)
        }
        _ = try installBindings(session, in: fixture.root, name: "Notebook")
        let state = try Data(contentsOf: file)
        try await fixture.store.saveStoryWorldBookEntry(extra)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.commitPluginWorldbookDeletion(review, scriptDirectory: fixture.root)
        }
        let rows = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(rows.contains(row) && rows.contains(extra))
        try await fixture.store.deleteStoryWorldBookEntry(id: extra.id)
        var changed = row
        changed.priority += 1
        try await fixture.store.saveStoryWorldBookEntry(changed)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.commitPluginWorldbookDeletion(review, scriptDirectory: fixture.root)
        }
        #expect(try Data(contentsOf: file) == state)
        try await fixture.store.saveStoryWorldBookEntry(row)
        let invalid = Data("unreadable".utf8)
        try invalid.write(to: file, options: .atomic)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.commitPluginWorldbookDeletion(review, scriptDirectory: fixture.root)
        }
        let current = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(current.contains(row))
        #expect(try Data(contentsOf: file) == invalid)
    }
}
