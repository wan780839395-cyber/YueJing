import Foundation
import Testing
@testable import YueJing

@MainActor
struct StorySessionDraftTests {
    @Test func independentBranchesRestoreExactDraftBytes() {
        let cache = StorySessionDraftCache()
        let parent = UUID(), branch = UUID()
        let original = "  借灯\r\nA\u{301}🌙 \n"
        let first = StoryActionDraftStore(cache: cache)
        first.open(parent)
        first.text = original
        first.close(parent)

        let second = StoryActionDraftStore(cache: cache)
        second.open(branch)
        #expect(second.text.isEmpty)
        second.text = "  \r\n"
        second.open(parent)
        #expect(second.text.utf8.elementsEqual(original.utf8))
        second.open(branch)
        #expect(second.text == "  \r\n")
        second.text = ""
        second.close(branch)
        #expect(cache.snapshot()[branch] == nil)
        first.open(parent)
        #expect(first.text.utf8.elementsEqual(original.utf8))
        let relaunched = StoryActionDraftStore(cache: StorySessionDraftCache())
        relaunched.open(parent)
        #expect(relaunched.text.isEmpty)
    }

    @Test func onlyTheCorrespondingSavedTurnConsumesTheDraft() {
        let cache = StorySessionDraftCache()
        let room = UUID(), request = UUID(), unrelated = UUID()
        let original = "  借灯\n"
        let store = StoryActionDraftStore(cache: cache)
        store.open(room)
        store.text = original
        store.sending("其他行动", as: unrelated)
        #expect(!store.needsCommitCheck)
        store.sending("借灯", as: request)
        store.clearIfCommitted { $0 == unrelated }
        #expect(store.text == original && store.needsCommitCheck)
        store.close(room)

        // Navigation can interrupt the response after its transaction finished.
        let next = StoryActionDraftStore(cache: cache)
        next.open(room)
        next.clearIfCommitted { _ in false }
        #expect(next.text == original)
        next.clearIfCommitted { $0 == request }
        #expect(next.text.isEmpty && !next.needsCommitCheck)
        next.text = original
        next.sending("借灯", as: unrelated)
        next.text = "借灯 "
        next.clearIfCommitted { $0 == unrelated }
        #expect(next.text == "借灯 ")
        next.sending("借灯", as: request)
        next.clearIfCommitted { $0 == request }
        #expect(next.text.isEmpty)
        next.text = "众人进门"
        let saved = next.localMessageReceipt()
        next.close(room)
        saved()
        store.open(room)
        #expect(store.text.isEmpty)
    }

    @Test func staleWritersAndDeletedSessionsCannotResurrectDrafts() {
        let cache = StorySessionDraftCache()
        let room = UUID()
        let first = StoryActionDraftStore(cache: cache)
        first.open(room)
        first.text = "初稿"
        let late = first.localMessageReceipt()
        let second = StoryActionDraftStore(cache: cache)
        second.open(room)
        late()
        #expect(second.text == "初稿" && !first.isEditing(room))
        second.text = "定稿"
        first.text = ""
        first.close(room)
        let current = StoryActionDraftStore(cache: cache)
        current.open(room)
        #expect(current.text == "定稿")
        cache.forget(room)
        current.text = "迟到的输入"
        #expect(!current.isEditing(room) && cache.snapshot()[room] == nil)
        current.close(room)
        first.open(room)
        #expect(first.text.isEmpty)
    }

    @Test func shelfRefreshPrunesRemovedBooksWithoutDroppingNewerEditors() {
        let cache = StorySessionDraftCache()
        let removed = UUID(), kept = UUID(), opened = UUID()
        let old = StoryActionDraftStore(cache: cache)
        old.open(removed)
        old.text = "已删书"
        old.open(kept)
        old.text = "保留的原局"
        let snapshot = cache.snapshot()
        old.open(opened)
        old.text = "新局"
        cache.discardDeleted(since: snapshot, keeping: [kept])
        #expect(cache.snapshot()[removed] == nil)
        #expect(old.isEditing(opened))
        let secondSnapshot = cache.snapshot()
        old.open(kept)
        #expect(old.text == "保留的原局")
        cache.discardDeleted(since: secondSnapshot, keeping: [opened])
        #expect(old.isEditing(kept))
        old.open(opened)
        #expect(old.text == "新局")
    }

    @Test func expandedEditorPreservesSelectedGraphemesAndInsertsAtTheCaret() throws {
        let prefix = "听🌙"
        let phrase = "e\u{301}🧑🏾‍🚀"
        let text = prefix + phrase + "。"
        let selection = NSRange(location: prefix.utf16.count, length: phrase.utf16.count)
        let edit = try #require(StoryDraftInsertion(text: text, selection: selection, opening: "“", closing: "”"))
        let changed = (text as NSString).replacingCharacters(in: selection, with: edit.replacement)
        #expect(changed == prefix + "“" + phrase + "”。")
        let selected = (changed as NSString).substring(with: edit.after)
        #expect(selected.utf8.elementsEqual(phrase.utf8))
        let end = NSRange(location: text.utf16.count, length: 0)
        let insert = try #require(StoryDraftInsertion(text: text, selection: end, opening: "*", closing: "*"))
        #expect(insert.replacement == "**" && insert.after == NSRange(location: end.location + 1, length: 0))
        let splitSurrogate = NSRange(location: 2, length: 0)
        #expect(StoryDraftInsertion(text: text, selection: splitSurrogate, opening: "(", closing: ")") == nil)
        for offset in 0...text.utf16.count {
            let caret = NSRange(location: offset, length: 0)
            let edit = StoryDraftInsertion(text: text, selection: caret, opening: "(", closing: ")")
            // The accent and the astronaut must each stay one whole character.
            let valid = [0, 1, 3, 5, 12, 13].contains(offset)
            #expect((edit != nil) == valid)
        }
        let halfAccent = NSRange(location: prefix.utf16.count, length: 1)
        #expect(StoryDraftInsertion(text: text, selection: halfAccent, opening: "(", closing: ")") == nil)
    }
}
