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

    @Test func trustedCardChoiceReplacesOnlyItsOwnUneditedSuffix() {
        let store = StoryActionDraftStore(cache: StorySessionDraftCache())
        let room = UUID(), source = UUID()
        let prefix = "  我写的🌙\r\n"
        func choice(_ previous: String = "") -> StoryInlineDraftChoice {
            .init(sessionID: room, sourceID: source, previousInput: previous)
        }
        store.open(room)
        store.text = prefix
        #expect(store.insertChoice("向东", from: choice()))
        #expect(store.text.utf8.elementsEqual((prefix + "向东").utf8))
        let unchanged = store.text
        store.text = unchanged
        let commandText = "“向西” | /trigger\n接着等"
        #expect(store.insertChoice(commandText, from: choice("向东")))
        #expect(store.text.utf8.elementsEqual((prefix + commandText).utf8))
        store.text += "。"
        #expect(store.insertChoice("休息", from: choice(commandText)))
        let manual = prefix + commandText + "。\n休息"
        #expect(store.text.utf8.elementsEqual(manual.utf8))
        let other = StoryInlineDraftChoice(sessionID: room, sourceID: UUID(), previousInput: "")
        #expect(store.insertChoice("明天", from: other))
        #expect(store.text.utf8.elementsEqual((manual + "\n明天").utf8))
        #expect(!store.insertChoice(" \n ", from: other))
    }

    @Test func cardAppendNeverReplaysSentTextOrWritesToAnotherEditor() {
        let cache = StorySessionDraftCache(), room = UUID(), source = UUID(), sent = UUID()
        let store = StoryActionDraftStore(cache: cache)
        func choice(_ previous: String) -> StoryInlineDraftChoice {
            .init(sessionID: room, sourceID: source, previousInput: previous)
        }
        store.open(room)
        #expect(store.insertChoice("看海", from: choice("")))
        #expect(store.insertChoice("看海\n拾贝", from: choice("看海")))
        #expect(store.text == "看海\n拾贝")
        store.sending(store.text, as: sent)
        #expect(!store.insertChoice("停下", from: choice("")))
        store.clearIfCommitted { $0 == sent }
        #expect(store.insertChoice("看海\n拾贝\n回家", from: choice("看海\n拾贝")))
        #expect(store.text == "回家")
        let newer = StoryActionDraftStore(cache: cache)
        newer.open(room)
        #expect(!store.insertChoice("旧页面", from: choice("")))
        #expect(newer.text == "回家")
        newer.open(UUID())
        #expect(!newer.insertChoice("别的分支", from: choice("")))
        #expect(newer.text.isEmpty)
    }

    @Test func leavingMidReplyRestoresOnlyUncommittedProseInItsOwnSession() {
        let cache = StorySessionDraftCache(), room = UUID(), other = UUID(), turn = UUID()
        let draft = StoryActionDraftStore(cache: cache)
        let fragment = "她回头，\n雨还没停"
        draft.open(room)
        draft.text = "等她"
        draft.sending("等她", as: turn)
        draft.rememberInterruption(turnID: turn, prose: fragment)
        draft.close(room)

        let next = StoryActionDraftStore(cache: cache)
        next.open(other)
        #expect(!next.hasInterruption)
        #expect(next.reconcileAfterInterruption { _ in false } == nil)
        next.open(room)
        draft.rememberInterruption(turnID: UUID(), prose: "过时回调")
        #expect(next.text == "等她" && next.needsCommitCheck && next.hasInterruption)
        #expect(next.reconcileAfterInterruption { _ in false } == fragment)
        #expect(next.text == "等她" && !next.needsCommitCheck)
        next.discardInterruption()
        next.close(room)
        next.open(room)
        #expect(!next.hasInterruption)

        // A continue request can have an empty composer. Keep the partial until
        // a fresh database read confirms whether the writer finished in time.
        next.text = ""
        next.rememberInterruption(turnID: turn, prose: fragment)
        next.close(room)
        next.open(room)
        #expect(next.hasInterruption)
        #expect(next.reconcileAfterInterruption { $0 == turn } == nil)
        #expect(!next.hasInterruption)
        next.text = "等她"
        next.sending("等她", as: turn)
        next.rememberInterruption(turnID: turn, prose: fragment)
        next.close(room)
        next.open(room)
        #expect(next.reconcileAfterInterruption { $0 == turn } == nil)
        #expect(next.text.isEmpty && !next.needsCommitCheck && !next.hasInterruption)
    }
}
