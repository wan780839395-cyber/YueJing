import Foundation
import Testing
@testable import ReaderDomain

@MainActor
struct StoryExtensionPromptEditsTests {
    private typealias Store = StoryHostPromptInjectionStore
    private typealias Prompt = StoryHostPromptInjection

    private func edit(_ content: String, action: String = "set") -> [String: Any] {
        ["id": "slot", "action": action, "role": "system", "position": "in_chat", "depth": 1, "content": content]
    }

    @Test func scopedEditsRestoreTheOriginalWithoutRevealingOrClearingTheSharedRow() throws {
        let suite = UUID().uuidString, session = UUID()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let page = StoryExtensionPromptEdits()
        let shared = Prompt(id: "slot", content: "shared")
        let original = Prompt(id: "slot", content: "private", depth: 2, order: 10, scope: "one")
        Store.save([shared, original], sessionID: session, defaults: defaults)
        let remove = edit("", action: "delete")
        #expect(!page.apply(remove, sessionID: session, scope: "one", defaults: defaults))
        #expect(page.apply(edit("base"), sessionID: session, scope: "one", defaults: defaults))
        let before = Store.load(sessionID: session, defaults: defaults)
        #expect(before.first == shared && before.last?.content == "base")
        #expect(page.apply(edit("base"), sessionID: session, scope: "one", defaults: defaults))
        #expect(Store.load(sessionID: session, defaults: defaults).last?.hostWriteRevision == before.last?.hostWriteRevision)
        #expect(page.apply(edit("temporary"), sessionID: session, scope: "one", defaults: defaults))
        #expect(!page.apply(remove, sessionID: session, scope: nil, defaults: defaults))
        #expect(page.apply(remove, sessionID: session, scope: "one", defaults: defaults))
        #expect(Store.load(sessionID: session, defaults: defaults) == [shared, original])
        #expect(page.apply(edit("base", action: "restore"), sessionID: session, scope: "one", defaults: defaults))
        #expect(Store.load(sessionID: session, defaults: defaults) == before)
        page.reset()
        #expect(!page.apply(remove, sessionID: session, scope: "one", defaults: defaults))
        #expect(Store.load(sessionID: session, defaults: defaults) == before)
    }

    @Test func lateCleanupCannotDeleteAnotherPagesReplacementEvenWhenItsTextMatches() throws {
        let suite = UUID().uuidString, session = UUID()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = StoryExtensionPromptEdits(), b = StoryExtensionPromptEdits()
        #expect(a.apply(edit("same"), sessionID: session, scope: nil, defaults: defaults))
        let original = try #require(Store.load(sessionID: session, defaults: defaults).first)
        #expect(b.apply(edit("changed"), sessionID: session, scope: nil, defaults: defaults))
        let c = StoryExtensionPromptEdits()
        #expect(c.apply(edit("same"), sessionID: session, scope: nil, defaults: defaults))
        let latest = try #require(Store.load(sessionID: session, defaults: defaults).first)
        #expect(latest == original && latest.hostWriteRevision != original.hostWriteRevision)
        #expect(!a.apply(edit("", action: "delete"), sessionID: session, scope: nil, defaults: defaults))
        #expect(!a.apply(edit("older", action: "restore"), sessionID: session, scope: nil, defaults: defaults))
        #expect(!Store.replacePrompt(id: "slot", scope: nil, sessionID: session, expected: original,
                                     with: nil, defaults: defaults))
        #expect(Store.load(sessionID: session, defaults: defaults).first?.hostWriteRevision == latest.hostWriteRevision)
        let legacy = Data(#"{"id":"slot","role":"system","content":"same","position":"in_chat","depth":1,"order":0}"#.utf8)
        let decoded = try JSONDecoder().decode(Prompt.self, from: legacy)
        #expect(decoded.hostWriteRevision == nil && decoded == latest)
    }

    @Test func temporaryPreviewPromptsLeaveNoChangeAndNeverEscapeASealedWorkspace() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "试算")
        let frame = try await fixture.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: nil)
        let page = StoryExtensionPromptEdits()
        let remove = edit("", action: "delete")
        #expect(page.apply(edit("temporary"), sessionID: session.id, scope: nil, workspace: frame))
        #expect(frame.prompt(id: "slot", scope: nil)?.content == "temporary" && frame.hasChanges)
        #expect(page.apply(remove, sessionID: session.id, scope: nil, workspace: frame))
        #expect(frame.prompt(id: "slot", scope: nil) == nil && !frame.hasChanges)
        let next = try await fixture.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: nil)
        next.upsertPrompts([.init(id: "slot", content: "next")])
        #expect(!page.apply(remove, sessionID: session.id, scope: nil, workspace: next))
        #expect(next.prompt(id: "slot", scope: nil)?.content == "next")
        _ = try frame.snapshot(sealing: true)
        #expect(!page.apply(edit("late"), sessionID: session.id, scope: nil, workspace: frame))
        #expect(Store.load(sessionID: session.id).isEmpty)
    }
}
