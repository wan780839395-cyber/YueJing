import Foundation
import Testing
import UIKit
@testable import ReaderDomain
@testable import YueJing

@MainActor
struct StoryTheaterScrollTests {
    @Test func idleDragToEndSurvivesHeightEstimatesAndReversingStopsImmediately() {
        var motion = StoryTheaterFollow()
        motion.beginDrag()
        motion.drag(translationY: -60, gap: 30)
        #expect(!motion.pinned)
        motion.observe(gap: 0.25, coasting: false)
        #expect(motion.pinned)
        // A web card settles before the finger lifts. Do not move under the finger.
        motion.observe(gap: 220, coasting: false)
        #expect(!motion.shouldCorrect(gap: 220, touching: true))
        motion.endDrag(gap: 220)
        #expect(motion.shouldCorrect(gap: 220, touching: false))
        motion.finishLayout(coasting: false)
        #expect(motion.shouldCorrect(gap: 38, touching: false))
        #expect(!motion.shouldCorrect(gap: -8, touching: false))

        motion.beginDrag()
        motion.drag(translationY: -4, gap: 0)
        motion.drag(translationY: 4, gap: 0)
        motion.endDrag(gap: 0)
        motion.observe(gap: 0, coasting: true)
        #expect(!motion.pinned)
        #expect(!motion.shouldCorrect(gap: 500, touching: false))
        motion.jumpToEnd()
        #expect(motion.shouldCorrect(gap: 500, touching: false))
        motion.beginDrag()
        motion.jumpToEnd()
        #expect(!motion.pinned)
    }

    @Test func flingLatchesOnlyAtTheEndAndSettledReadingStaysFree() {
        var motion = StoryTheaterFollow()
        motion.beginDrag()
        motion.drag(translationY: -180, gap: 480)
        motion.endDrag(gap: 300)
        motion.observe(gap: 280, coasting: false)
        motion.finishLayout(coasting: true)
        motion.observe(gap: 10, coasting: true)
        #expect(!motion.pinned)
        motion.observe(gap: -3, coasting: true)
        motion.finishLayout(coasting: false)
        #expect(motion.shouldCorrect(gap: 120, touching: false))

        motion.beginDrag()
        motion.drag(translationY: -40, gap: 20)
        motion.endDrag(gap: 20)
        motion.finishLayout(coasting: false)
        // A view collapses while reading. Landing at zero this way is not consent.
        motion.observe(gap: 0, coasting: false)
        motion.observe(gap: 300, coasting: false)
        #expect(!motion.pinned)
    }

    private func afterLayout() async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { resume.resume() }
        }
    }

    private final class PressedScroll: UIScrollView {
        var pressed = false
        override var isTracking: Bool { pressed || super.isTracking }
    }

    @Test func pressingThroughLastSmallIncrementRechecksOnlyAfterRelease() async {
        let view = PressedScroll(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        let marker = UIView(), tail = StoryTheaterScroll()
        view.contentSize = CGSize(width: 320, height: 3000)
        tail.install(view, marker: marker)
        _ = tail.jumpToEnd()
        await afterLayout()
        #expect(view.contentOffset.y == 2400)
        #expect(tail.canAlignCommittedReply)
        view.pressed = true
        #expect(!tail.canAlignCommittedReply)
        view.contentSize.height += 32
        await afterLayout()
        #expect(view.contentOffset.y == 2400)
        tail.contactEnded()
        view.pressed = false
        await afterLayout()
        #expect(view.contentOffset.y == 2432)

        view.pressed = true
        view.contentSize.height += 32
        tail.contactEnded()
        tail.readEarlier()
        view.pressed = false
        await afterLayout()
        #expect(view.contentOffset.y == 2432 && !tail.follow.pinned)
        #expect(!tail.canAlignCommittedReply)
        tail.jumpToEnd()
        tail.setActive(false)
        #expect(!tail.canAlignCommittedReply)
        tail.uninstall(marker: marker)
    }

    @Test func attachedScrollCorrectsSilentOffsetsReflowAndKeyboardUntilReaderLeaves() async {
        let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 500))
        view.contentSize = CGSize(width: 320, height: 3500)
        view.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 20, right: 0)
        let tail = StoryTheaterScroll()
        let marker = UIView()
        tail.install(view, marker: marker)
        let plugin = tail.replyAnchor(userRequestedReplacement: false)
        #expect(plugin == nil)
        tail.startReply(plugin)
        await afterLayout()
        #expect(!tail.follow.pinned)
        #expect(tail.away)
        let preview = tail.replyAnchor(userRequestedReplacement: true)
        #expect(preview != nil)
        tail.readEarlier()
        tail.startReply(preview)
        await afterLayout()
        #expect(view.contentOffset.y != 3020 && !tail.follow.pinned)
        tail.startReply(tail.replyAnchor(userRequestedReplacement: true))
        await afterLayout()
        #expect(view.contentOffset.y == 3020)
        #expect(!tail.away)

        view.contentOffset.y = 1100
        await afterLayout()
        #expect(view.contentOffset.y == 3020)
        view.contentSize.height += 900
        view.bounds.size.height = 300
        view.contentInset.bottom = 68
        await afterLayout()
        #expect(view.contentOffset.y == 4168)
        view.contentSize.height += 300
        tail.readEarlier()
        view.contentOffset.y = 800
        await afterLayout()
        #expect(view.contentOffset.y == 800)
        #expect(tail.away)

        let didJump = tail.jumpToEnd()
        #expect(didJump)
        await afterLayout()
        #expect(view.contentOffset.y == 4468)
        tail.setActive(false)
        view.contentOffset.y = 700
        await afterLayout()
        #expect(view.contentOffset.y == 700)
        tail.setActive(true)
        await afterLayout()
        #expect(view.contentOffset.y == 4468)
        let next = UIView()
        tail.install(view, marker: next)
        tail.uninstall(marker: marker)
        view.contentOffset.y = 100
        await afterLayout()
        #expect(view.contentOffset.y == 4468)
        view.contentOffset.y = 600
        tail.uninstall(marker: next)
        await afterLayout()
        #expect(view.contentOffset.y == 600)
    }

    @Test func noisyStreamRendersPlainProseWithoutChangingOriginalOrEnablingAnImageTag() async throws {
        let safe = "月亮🌙\u{200D}✨\t我听见 e\u{301}。\r\n第二行保留\\u0000 和 👩‍👧。"
        let raw = "\u{1B}" + safe + "\u{0007}\u{0086}\u{007F}"
        let output = StoryProseControls.cleaned(raw)
        #expect(StoryProseControls.containsNoise(raw))
        #expect(!StoryProseControls.containsNoise(safe))
        #expect(output.utf8.elementsEqual(safe.utf8))
        let stream = StoryStreamingStore()
        stream.begin(actionText: "走近")
        stream.update(narration: raw)
        let sample = await StoryStreamingPreview.prepare(raw)
        let preview = try #require(sample)
        #expect(preview.prose.utf8.elementsEqual(safe.utf8))
        #expect(preview.formatted == StorySessionTheaterView.formatProse(safe))
        #expect(stream.latestNarration.utf8.elementsEqual(raw.utf8))
        stream.reset()
        let broken = "[im\u{7}g: draft]"
        #expect(StoryImageTagParser.split(broken) == [.text(broken)])
        let text = StoryProseControls.cleaned("\u{0}原文\n[img: Moon]\n\u{1F}")
        #expect(StoryImageTagParser.split(text) == [.text("原文\n"), .imagePrompt("Moon"), .text("\n")])
    }

    @Test func onlyReplacingTheLatestAnswerUsesItsOriginalRow() {
        let tip = UUID(), previous = UUID()
        for kind in [StoryGenerationType.regenerate, .swipe, .normal] {
            #expect(StoryLiveReplySlot.replacement(type: kind, target: tip, latest: tip) == tip)
            #expect(StoryLiveReplySlot.replacement(type: kind, target: previous, latest: tip) == nil)
            #expect(StoryLiveReplySlot.replacement(type: kind, target: nil, latest: nil) == nil)
        }
        for kind in [StoryGenerationType.continue, .quiet, .impersonate] {
            #expect(StoryLiveReplySlot.replacement(type: kind, target: tip, latest: tip) == nil)
        }
    }

    @Test func destructiveChoiceNamesTheExactRangeAndResumeKeepsTheSelectedAct() {
        let room = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "归途", roleKind: .original,
                                roleName: "云", premise: "", opening: "", presetID: nil, createdAt: Date())
        let acts = (1...7).map { StoryTurn(id: UUID(), sequence: $0, action: "启程", narration: "渡口\($0)") }
        let choices = StoryTurnReview(session: room, target: acts[4], turns: acts, intent: .remove)
        #expect(choices.actions == [.deleteOnly, .deleteThroughLatest])
        #expect(choices.title(.deleteOnly) == "只删除第 5 幕")
        #expect(choices.title(.deleteThroughLatest) == "删除第 5 至 7 幕")
        #expect(choices.explanation(.deleteThroughLatest).contains("第 4 幕末"))
        let resume = StoryTurnReview(session: room, target: acts[4], turns: acts, intent: .resume)
        #expect(resume.actions == [.continueFromHere])
        #expect(resume.explanation(.continueFromHere).contains("第 6 幕"))
        let last = StoryTurnReview(session: room, target: acts[6], turns: acts, intent: .remove)
        #expect(last.actions == [.deleteThroughLatest])
        #expect(last.title(.deleteThroughLatest) == "删除第 7 幕")
        let first = StoryTurnReview(session: room, target: acts[0], turns: acts, intent: .remove)
        #expect(first.explanation(.deleteThroughLatest).contains("故事开场"))
    }

    @Test func newProseScrollPolicyDefaultsToProseStartAndRoundTripsStoredChoice() {
        #expect(StoryNewProseScrollPolicy.resolved(from: nil) == .proseStart)
        #expect(StoryNewProseScrollPolicy.resolved(from: "unknown") == .proseStart)
        #expect(StoryNewProseScrollPolicy.resolved(from: StoryNewProseScrollPolicy.Mode.proseStart.rawValue) == .proseStart)
        #expect(StoryNewProseScrollPolicy.resolved(from: StoryNewProseScrollPolicy.Mode.followTail.rawValue) == .followTail)
    }

    @Test func inlineDisclosureLayoutMutationReleasesBottomPinAndKeepsUnfoldedRecentActsMeasured() async {
        let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        view.contentSize = CGSize(width: 320, height: 3000)
        let tail = StoryTheaterScroll()
        let marker = UIView()
        tail.install(view, marker: marker)
        _ = tail.jumpToEnd()
        await afterLayout()
        #expect(view.contentOffset.y == 2400 && tail.follow.pinned)

        // Expanding a `<details>` card (心声) calls readEarlier() before mutating height,
        // so contentSize growth must keep the reader anchored in place instead of yanking to bottom.
        tail.readEarlier()
        view.contentSize.height += 480
        await afterLayout()
        #expect(view.contentOffset.y == 2400 && !tail.follow.pinned)
        tail.uninstall(marker: marker)

        // Recent unfolded turns stay measured outside LazyVStack while folded history stays lazy.
        let three = (1...3).map { StoryTurn(id: UUID(), sequence: $0, action: "行", narration: "文\($0)") }
        let threeSplit = StoryIndexedTurns(turns: three).splitForLayout(foldedPrefixCount: 0)
        #expect(threeSplit.lazy.isEmpty && threeSplit.measured.map(\.offset) == [0, 1, 2])

        let seven = (1...7).map { StoryTurn(id: UUID(), sequence: $0, action: "行", narration: "文\($0)") }
        let sevenSplit = StoryIndexedTurns(turns: seven).splitForLayout(foldedPrefixCount: 2)
        #expect(sevenSplit.lazy.map(\.offset) == [0, 1] && sevenSplit.measured.map(\.offset) == [2, 3, 4, 5, 6])

        let clamped = StoryIndexedTurns(turns: seven).splitForLayout(foldedPrefixCount: 99)
        #expect(clamped.lazy.map(\.offset) == [0, 1, 2, 3, 4] && clamped.measured.map(\.offset) == [5, 6])
    }
}
