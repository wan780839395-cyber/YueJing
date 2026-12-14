import Foundation
import os
import Testing
@testable import ReaderDomain

struct StoryIllustrationRecoveryTests {
    private typealias Archive = StoryImageGalleryArchive
    private typealias Scene = StoryIllustrationScene
    private typealias Source = StoryIllustrationSource

    private func rootDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func turn(_ text: String, id: UUID = UUID(), sequence: Int = 6,
                      speaker: String? = nil, speakerID: UUID? = nil, swipe: Int? = nil) -> StoryTurn {
        let envelope = speaker.map { StoryMessageEnvelope(kind: .assistant, speaker: $0, speakerID: speakerID, swipeIndex: swipe) }
        return StoryTurn(id: id, sequence: sequence, action: "", narration: text, envelope: envelope)
    }

    private func scene(_ turn: StoryTurn, _ prompt: String, index: Int? = 0,
                       slot: String = "0-text-1", count: Int? = 1) -> Scene {
        Scene(source: Source(turn: turn), slot: slot, originalPrompt: prompt, imageIndex: index, promptCount: count)
    }

    @discardableResult
    private func draw(_ scene: Scene, _ label: String, _ session: UUID, _ root: URL,
                      previous: UUID? = nil) throws -> StoryImageGalleryRecord {
        let rows = try Archive.append(sessionID: session, scene: scene, prompt: label, basePrompt: scene.originalPrompt,
                                      styleID: "default", image: Data(label.utf8), previousID: previous, root: root)
        return try #require(rows.first)
    }

    @Test func legacyCardSurvivesTextCleanupAndManualVersionsWithoutChangingOrigin() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), original = turn("乱码\n风过松林。\n[img: mist]")
        let cleaned = turn("风过松林。\n[img: mist]", id: original.id, speaker: "山客")
        let old = scene(original, "mist", index: nil, slot: "1-text-1", count: nil)
        let target = scene(cleaned, "mist")
        let first = try draw(old, "旧画", id, root)
        let bytes = try Data(contentsOf: Archive.imageURL(for: first, root: root))
        #expect(old.key != target.key)
        // A real older index has no candidate field, including for a cast
        // whose current speaker has since become known.
        let encoded = try JSONEncoder().encode(first)
        var json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var shot = try #require(json["scene"] as? [String: Any])
        var owner = try #require(shot["source"] as? [String: Any])
        owner.removeValue(forKey: "candidate")
        shot["source"] = owner
        json["scene"] = shot
        let legacy = try JSONDecoder().decode(StoryImageGalleryRecord.self, from: JSONSerialization.data(withJSONObject: json))
        let priorIndex = StoryImageGalleryIndex([legacy], sessionID: id)
        #expect(priorIndex.match(target).selected == first.id)
        let stranger = turn(original.narration, speaker: "过客", swipe: 1)
        #expect(priorIndex.match(scene(stranger, "mist")).selected == nil)
        for _ in 0..<3 {
            let rows = try Archive.records(sessionID: id, root: root)
            let lookup = StoryImageGalleryIndex(rows, sessionID: id)
            let found = lookup.match(target, composedPrompt: "画风改变不影响旧图")
            #expect(found.selected == first.id && found.versions == [first.id])
            #expect(rows.count == 1 && rows.first?.scene == old)
        }
        let fresh = try draw(target, "主动重绘", id, root, previous: first.id)
        #expect(fresh.previousImageID == first.id)
        let newer = try Archive.records(sessionID: id, root: root)
        #expect(newer.filter(\.isSelected).map(\.id) == [fresh.id])
        let selected = try Archive.select(first.id, sessionID: id, root: root)
        let restored = StoryImageGalleryIndex(selected, sessionID: id).match(target)
        #expect(restored.selected == first.id && restored.versions == [fresh.id, first.id])
        let prior = try #require(selected.first { $0.id == first.id })
        #expect(prior.scene == old && prior.displayScene == target)
        #expect(try Data(contentsOf: Archive.imageURL(for: prior, root: root)) == bytes)
        #expect(try Data(contentsOf: Archive.imageURL(for: fresh, root: root)) == Data("主动重绘".utf8))
        #expect(StoryImageGalleryIndex(selected, sessionID: UUID()).match(target).selected == nil)

        let duplicateSession = UUID()
        let oldReply = turn("多余符号。[img: mist]", id: original.id)
        let earlier = try draw(scene(oldReply, "mist", index: nil, count: nil), "早期画", duplicateSession, root)
        let latest = try draw(scene(original, "mist", index: nil, count: nil), "最近画", duplicateSession, root)
        let duplicates = StoryImageGalleryIndex(try Archive.records(sessionID: duplicateSession, root: root),
                                                 sessionID: duplicateSession)
        #expect(duplicates.match(target).selected == latest.id)
        #expect(duplicates.match(scene(oldReply, "mist")).selected == earlier.id)

        // The card survives a cosmetic edit. Sending it back to a model as a
        // style guide still requires an explicit choice of the updated version.
        _ = try Archive.chooseStyleReference(latest.id, sessionID: duplicateSession, root: root)
        let revised = turn(cleaned.narration, id: original.id)
        let current = scene(revised, "mist")
        try Archive.reconcileEdit(from: original, to: revised, sessionID: duplicateSession, root: root)
        #expect(try Archive.styleReferencePath(for: current, sessionID: duplicateSession, root: root) == nil)
        _ = try Archive.chooseStyleReference(latest.id, sessionID: duplicateSession, root: root)
        let reselected = try Archive.styleReferencePathAndSource(for: current, sessionID: duplicateSession, root: root)
        #expect(reselected?.source.contentDigest == Source(turn: revised).contentDigest)
    }

    @Test func repeatedPromptsAndSpeakersDoNotStealAnotherShot() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), speaker = UUID()
        let text = "举灯。\n[img: lamp]\n吹熄。\n[img: lamp]"
        let owner = turn(text, speaker: "甲", speakerID: speaker)
        let first = scene(owner, "lamp", count: 2)
        let second = scene(owner, "lamp", index: 1, slot: "0-text-3", count: 2)
        let lit = try draw(first, "亮", id, root)
        let partial = StoryImageGalleryIndex([lit], sessionID: id)
        #expect(!partial.match(second).hasPriorWork)
        let dark = try draw(second, "暗", id, root)
        let rows = try Archive.records(sessionID: id, root: root)
        let index = StoryImageGalleryIndex(rows, sessionID: id)
        let equivalent = turn("去掉行首多余符号。\n" + text, id: owner.id, speaker: "甲", speakerID: speaker)
        #expect(index.match(scene(equivalent, "lamp", slot: "2-text-1", count: 2)).selected == lit.id)
        #expect(index.match(scene(equivalent, "lamp", index: 1, slot: "2-text-3", count: 2)).selected == dark.id)
        let differentActor = turn(text, speaker: "甲", speakerID: UUID())
        let differentReply = turn("雪停。\n[img: lamp]", speaker: "甲", speakerID: speaker)
        let differentTurn = turn(text, sequence: 7, speaker: "甲", speakerID: speaker)
        for other in [differentActor, differentReply, differentTurn] {
            #expect(index.match(scene(other, "lamp", count: 2)).selected == nil)
        }
        #expect(index.match(scene(owner, "torch", count: 2)).selected == nil)
        let shifted = turn("只剩一盏灯。\n[img: lamp]", id: owner.id, speaker: "甲", speakerID: speaker)
        #expect(try Archive.reconcileEdit(from: owner, to: shifted, sessionID: id, root: root) == nil)
        let uncertain = index.match(scene(shifted, "lamp"))
        #expect(uncertain.ambiguous && uncertain.selected == nil)
        let legacy = scene(owner, "lamp", index: nil, slot: "0-text-1", count: nil)
        let old = try draw(legacy, "旧灯", id, root)
        let oldIndex = StoryImageGalleryIndex([old], sessionID: id)
        let ambiguous = oldIndex.match(scene(equivalent, "lamp", index: 1, slot: "2-text-3", count: 2))
        #expect(ambiguous.ambiguous && ambiguous.selected == nil)

        let panel = "前文[img: lamp]\n" + "```html\n<div>[img: lamp][img: lamp]</div>\n```"
        let order = StoryShotOrder(text: panel, segments: StoryImageTagParser.split(panel))
        #expect(order.ordinal(proposed: nil, slot: "0-html-1-0", original: "lamp") == 1)
        #expect(order.ordinal(proposed: nil, slot: "0-html-1-1", original: "lamp") == 2)
        #expect(order.ordinal(proposed: nil, slot: "1-html-1-1", original: "lamp") == 2)
        #expect(order.ordinal(proposed: nil, slot: "0-html-2-1", original: "lamp") == nil)
    }

    @Test func reconciledImageFollowsOnlyTheRetainedReplyAcrossNestedForks() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = UUID(), child = UUID(), nested = UUID()
        let removed = turn("另一幕。[img: lake]")
        let previous = turn("乱码。\n[img: lake]\n月落。\n[img: lake]", sequence: 7)
        let saved = turn("湖边。\n[img: lake]\n月落。\n[img: lake]", id: previous.id, sequence: 7)
        let first = try draw(scene(previous, "lake", index: nil, count: nil), "初月", parent, root)
        let second = try draw(scene(previous, "lake", index: nil, slot: "0-text-3", count: nil), "月落", parent, root)
        _ = try draw(scene(removed, "lake"), "被删的第六幕", parent, root)
        _ = try draw(scene(turn("未来。[img: lake]", sequence: 8), "lake"), "未来", parent, root)

        // This edit took place on the previous release, before reconciliation
        // existed. The first operation after upgrade is a fork or a deletion.
        let owners = try Archive.legacyTurnIDs(sessionID: parent, through: 7, root: root)
        #expect(owners == Set([previous.id]))
        #expect(try Archive.legacyTurnIDs(sessionID: parent, through: 6, root: root).isEmpty)
        for (cut, mapping, sequence) in [(7, [Int: Int](), 7), (5, [7: 6], 6)] {
            let legacyChild = UUID()
            try Archive.fork(from: parent, to: legacyChild, through: cut, remapped: mapping,
                             retainedTurns: [saved], root: root)
            let copies = try Archive.records(sessionID: legacyChild, root: root)
            let lookup = StoryImageGalleryIndex(copies, sessionID: legacyChild)
            let reply = turn(saved.narration, sequence: sequence)
            let recovered = lookup.match(scene(reply, "lake", index: 1, slot: "2-text-3", count: 2))
            #expect(copies.first { $0.id == recovered.selected }?.sourceImageID == second.id)
            #expect(copies.allSatisfy { $0.sourceSequence != 8 })
            if cut == 5 { #expect(copies.count == 2) }
        }
        let unchanged = try Archive.records(sessionID: parent, root: root)
        #expect(unchanged.allSatisfy { $0.linkedScene == nil })
        try Archive.reconcileEdit(from: previous, to: saved, sessionID: parent, root: root)
        let originals = try Archive.records(sessionID: parent, root: root)
        #expect(originals.first { $0.id == second.id }?.scene?.source?.contentDigest == Source(turn: previous).contentDigest)
        try Archive.fork(from: parent, to: child, through: 5, remapped: [7: 6], root: root)
        try Archive.fork(from: child, to: nested, through: 4, remapped: [6: 5], root: root)
        for (branch, number) in [(child, 6), (nested, 5)] {
            let rows = try Archive.records(sessionID: branch, root: root)
            #expect(rows.count == 2 && rows.allSatisfy { $0.sourceSequence == 7 })
            let index = StoryImageGalleryIndex(rows, sessionID: branch)
            let newRow = turn(saved.narration, sequence: number)
            let lit = index.match(scene(newRow, "lake", slot: "1-text-1", count: 2))
            let dark = index.match(scene(newRow, "lake", index: 1, slot: "1-text-3", count: 2))
            #expect(rows.first { $0.id == lit.selected }?.sourceImageID == first.id)
            #expect(rows.first { $0.id == dark.selected }?.sourceImageID == second.id)
            #expect(rows.allSatisfy { $0.displayScene?.source?.sequence == number })
        }
        #expect(try Archive.records(sessionID: parent, root: root) == originals)
    }

    @Test func automaticImagesRequireANewSavedReplyAndConsumeEachShotOnce() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID()
        let original = turn("乱码\n灯亮。[img: lamp]\n灯灭。[img: lamp]")
        let cleaned = turn("灯亮。[img: lamp]\n灯灭。[img: lamp]", id: original.id)
        let first = scene(original, "lamp", count: 2)
        let left = scene(cleaned, "lamp", count: 2)
        let right = scene(cleaned, "lamp", index: 1, slot: "0-text-3", count: 2)
        let empty = StoryImageGalleryIndex([], sessionID: session)
        var pending = StoryAutomaticIllustrations()
        var submissions = 0
        func mount(_ card: Scene, busy: Bool = false) {
            if pending.claim(card, existing: empty.match(card), hasJob: busy) { submissions += 1 }
        }
        mount(first)
        #expect(submissions == 0)
        pending.allow(Source(turn: original))
        mount(Scene(source: nil, slot: "stream", originalPrompt: "lamp", imageIndex: 0))
        mount(scene(turn(original.narration), "lamp", count: 2))
        #expect(submissions == 0)
        mount(first)
        pending.allow(Source(turn: original))
        mount(first)
        mount(scene(original, "lamp", slot: "1-text-1", count: 2))
        let edit = try #require(try Archive.reconcileEdit(from: original, to: cleaned, sessionID: session, root: root))
        pending.followEdit(edit)
        mount(left)
        #expect(submissions == 1)
        mount(right)
        mount(right)
        #expect(submissions == 2)
        pending = .init()
        mount(left)
        mount(right)
        #expect(submissions == 2)
        let previous = try draw(left, "保存过的图", session, root)
        let alreadyDrawn = StoryImageGalleryIndex([previous], sessionID: session)
        pending.allow(Source(turn: cleaned))
        let duplicate = pending.claim(left, existing: alreadyDrawn.match(left), hasJob: false)
        #expect(!duplicate)
        mount(right, busy: true)
        mount(right)
        #expect(submissions == 2)
        let regenerated = turn("雨停。[img: sunrise]")
        let replacement = scene(regenerated, "sunrise")
        mount(replacement)
        #expect(submissions == 2)
        pending.allow(Source(turn: regenerated))
        mount(replacement)
        mount(replacement)
        #expect(submissions == 3)
    }

    @Test func continuationRetainsThePrefixAndOnlyArmsNewOrdinals() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID(), actor = UUID()
        let before = "乱码。\n举灯。[img: lamp]\n熄灯。[img: lamp]\n缺图。[img: cloud]"
        let after = before + "\n再次点灯。[img: lamp]\n天亮。[img: morning]"
        let first = turn(before, speaker: "甲", speakerID: actor)
        let second = turn(after, speaker: "甲", speakerID: actor, swipe: 1)
        let lit = try draw(scene(first, "lamp", index: nil, count: nil), "点灯", session, root)
        let dark = try draw(scene(first, "lamp", index: 1, slot: "0-text-3", count: 2), "熄灯", session, root)
        let plan = try #require(StoryAutomaticIllustrations.Continuation(prefix: first, saved: second))
        let link = try #require(try Archive.reconcileContinuation(from: first, prefix: first, to: second,
                                                                  sessionID: session, root: root))
        var pending = StoryAutomaticIllustrations()
        pending.allow(Source(turn: first))
        pending.followEdit(link)
        let rows = try Archive.records(sessionID: session, root: root)
        #expect(rows.count == 2 && rows.first?.scene == dark.scene)
        let index = StoryImageGalleryIndex(rows, sessionID: session)
        let cards = [
            scene(second, "lamp", count: 3),
            scene(second, "lamp", index: 1, slot: "0-text-3", count: 3),
            scene(second, "cloud", index: 2, slot: "0-text-5"),
            scene(second, "lamp", index: 3, slot: "0-text-7", count: 3),
            scene(second, "morning", index: 4, slot: "0-text-9")
        ]
        #expect(cards.map { index.match($0).selected } == [lit.id, dark.id, nil, nil, nil])
        var sends: [Int] = []
        func scroll(_ gallery: StoryImageGalleryIndex) {
            for (number, card) in cards.enumerated() {
                if pending.claim(card, existing: gallery.match(card), hasJob: false) { sends.append(number) }
            }
        }
        scroll(index)
        pending.allow(Source(turn: second), awaitingPrefix: true)
        scroll(index)
        #expect(sends.isEmpty)
        let authorized = pending.resume(plan)
        #expect(authorized)
        let empty = StoryImageGalleryIndex([], sessionID: session)
        let filtered = scene(second, "lamp", index: 3, slot: "0-text-7", count: 2)
        let uncertain = pending.claim(filtered, existing: empty.match(filtered), hasJob: false)
        #expect(uncertain == false)
        scroll(empty) // Even an unreadable or absent gallery cannot re-arm a retained shot.
        scroll(index)
        #expect(sends == [3, 4])
        var repeated = StoryAutomaticIllustrations()
        repeated.allow(Source(turn: second), awaitingPrefix: true)
        repeated.resume(plan)
        let later = repeated.claim(cards[3], existing: index.match(cards[3]), hasJob: false)
        #expect(later)
        let sameWords = turn(after, speaker: "甲", speakerID: actor, swipe: 2)
        let otherSpeaker = turn(after, speaker: "甲", speakerID: UUID(), swipe: 1)
        #expect(index.match(scene(sameWords, "lamp", count: 3)).selected == nil)
        #expect(index.match(scene(otherSpeaker, "lamp", count: 3)).selected == nil)
        #expect(StoryAutomaticIllustrations.Continuation(prefix: first, saved: otherSpeaker) == nil)
        let unrelated = turn("另一幕。[img: lamp]", speaker: "甲", speakerID: actor, swipe: 1)
        #expect(StoryAutomaticIllustrations.Continuation(prefix: first, saved: unrelated) == nil)

        let variant = try draw(cards[0], "新角度", session, root, previous: lit.id)
        #expect(variant.previousImageID == lit.id)
        let updated = try Archive.records(sessionID: session, root: root)
        let current = StoryImageGalleryIndex(updated, sessionID: session)
        #expect(current.match(cards[0]).versions == [variant.id, lit.id])
        #expect(current.match(cards[0]).selected == variant.id)
        let restored = turn(before, speaker: "甲", speakerID: actor)
        #expect(current.match(scene(restored, "lamp", count: 2)).selected == lit.id)
        let displayed = try #require(updated.first { $0.id == lit.id })
        let projection = displayed.presented(using: [6: Source(turn: second)])
        #expect(projection.scene == lit.scene && projection.displayScene == cards[0])
        #expect(projection.isSelected == false)
        _ = try Archive.select(lit.id, sessionID: session, root: root, for: cards[0])
        let cleaned = turn(String(after.dropFirst(4)), id: second.id, speaker: "甲", speakerID: actor, swipe: 1)
        let edit = try #require(try Archive.reconcileEdit(from: second, to: cleaned, sessionID: session, root: root))
        pending.followEdit(edit)
        let oldGap = scene(cleaned, "cloud", index: 2, slot: "0-text-5")
        let retried = pending.claim(oldGap, existing: empty.match(oldGap), hasJob: false)
        #expect(retried == false)
        let child = UUID()
        try Archive.fork(from: session, to: child, through: 4, remapped: [6: 5], root: root)
        let inherited = try Archive.records(sessionID: child, root: root)
        let lookup = StoryImageGalleryIndex(inherited, sessionID: child)
        let branch = turn(cleaned.narration, sequence: 5, speaker: "甲", speakerID: actor, swipe: 1)
        let selected = lookup.match(scene(branch, "lamp", count: 3)).selected
        #expect(inherited.count == 3 && inherited.first { $0.id == selected }?.sourceImageID == lit.id)
        let earlier = turn(before, sequence: 5, speaker: "甲", speakerID: actor)
        let prior = lookup.match(scene(earlier, "lamp", index: 1, slot: "0-text-3", count: 2)).selected
        #expect(inherited.first { $0.id == prior }?.sourceImageID == dark.id)
        try checkShiftedSlots(root)
    }

    private func checkShiftedSlots(_ root: URL) throws {
        let id = UUID()
        let old = turn("乱码[img: lamp]", speaker: "甲")
        let saved = try draw(scene(old, "lamp"), "第一张", id, root)
        let clean = turn("[img: lamp]", id: old.id, speaker: "甲")
        try Archive.reconcileEdit(from: old, to: clean, sessionID: id, root: root)
        let next = turn("[img: lamp][img: lamp]", speaker: "甲", swipe: 1)
        try Archive.reconcileContinuation(from: clean, prefix: clean, to: next, sessionID: id, root: root)
        let first = scene(next, "lamp", index: 0, slot: "0-text-0", count: 2)
        let second = scene(next, "lamp", index: 1, slot: "0-text-1", count: 2)
        let later = try draw(second, "第二张", id, root)
        let rows = try Archive.records(sessionID: id, root: root)
        let index = StoryImageGalleryIndex(rows, sessionID: id)
        #expect(index.match(first).versions == [saved.id] && index.match(first).selected == saved.id)
        #expect(index.match(second).versions == [later.id] && index.match(second).selected == later.id)
    }

    @Test func continuationWithReviewedPrefixCanReceiveALateImageWithoutOverridingASelection() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID()
        let old = turn("乱码。\n相逢。[img: rain]", speaker: "乙")
        let prefix = turn("相逢。[img: rain]", id: old.id, speaker: "乙")
        // A plugin keeps the selected ordinal while the archived copy moves.
        let archived = turn(old.narration, id: old.id, speaker: "乙", swipe: 2)
        let next = turn(prefix.narration + "\n离别。[img: rain]", speaker: "乙", swipe: 0)
        let previous = scene(old, "rain")
        let ticket = Archive.RenderTicket(sessionID: session, scene: previous)
        try Archive.reconcileContinuation(from: archived, prefix: prefix, to: next, sessionID: session, root: root)
        let card = scene(next, "rain", count: 2)
        let chosen = try draw(card, "新图", session, root)
        let saved = try Archive.append(sessionID: session, scene: previous, prompt: "晚到",
            basePrompt: "rain", styleID: "default", image: Data("晚到".utf8), root: root, ticket: ticket)
        let late = try #require(saved.first)
        let index = StoryImageGalleryIndex(saved, sessionID: session)
        #expect(late.scene == previous)
        #expect(index.match(card).selected == chosen.id && index.match(card).versions == [late.id, chosen.id])
        #expect(index.match(scene(archived, "rain")).selected == late.id)
        #expect(index.match(previous).selected == nil)
        #expect(index.match(scene(next, "rain", index: 1, slot: "0-text-3", count: 2)).selected == nil)
        _ = try Archive.chooseStyleReference(late.id, sessionID: session, root: root)
        #expect(try Archive.styleReferencePath(for: card, sessionID: session, root: root) == nil)
        _ = try Archive.chooseStyleReference(late.id, sessionID: session, root: root, for: card)
        let explicit = try Archive.styleReferencePath(for: card, sessionID: session, root: root)
        let file = try Archive.imageURL(for: late, root: root)
        #expect(explicit == file.path)
    }

    // A swipe after submission must retain the paid original, even with
    // identical image tags. A swipe before submission must send nothing.
    @Test func lateRenderRemainsOnTheSubmittedSwipeAndStaleRetryNeverPosts() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let chat = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"访客","character_name":"守门人"}
        {"name":"守门人","is_user":false,"mes":"雨停了。[img: gate]","swipe_id":0,"swipes":["雨停了。[img: gate]","雨还在下。[img: gate]"]}
        """#.utf8))
        let session = try await f.store.importStoryChat(chat, title: "两版山门")
        let service = f.service, id = session.id
        defer { try? Archive.clear(sessionID: id) }
        let first = try #require(try await f.store.storyTurns(sessionID: id).first)
        let frame = scene(first, "gate")
        let ticket = Archive.RenderTicket(sessionID: id, scene: frame)
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let sends = OSAllocatedUnfairLock(initialState: 0)
        let fetch: StoryImageGenerator.Fetch = { request in
            #expect(request.httpMethod == "POST")
            sends.withLock { $0 += 1 }
            _ = try await service.selectStoryReply(1, sessionID: id, expected: first)
            return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
        }
        let scheduler = StoryTaskScheduler(policy: .init())
        let limiter = StoryImageGenerationLimiter(maxConcurrent: 1)
        @Sendable func draw(_ queue: (@Sendable (Bool) async -> Void)? = nil) async throws -> StoryCinemaRender {
            try await StoryImageGenerator.$transportQueues.withValue((scheduler, limiter)) {
                try await StoryCinemaShot.render(sessionID: id, scene: frame, base: "gate",
                    style: .builtInPresets[0], genre: .general, retake: .init(),
                    configuration: .init(endpoint: endpoint, model: "test"), automatic: false, store: service.store,
                    onQueueStateChange: queue, fetch: fetch)
            }
        }
        let late = try await draw()
        let finished = await scheduler.snapshot(sessionID: id, turn: first.sequence)
        #expect(finished.entries.count == 1 && finished.entries.first?.phase == .succeeded)
        let rows = try Archive.append(sessionID: id, scene: frame, prompt: late.prompt,
            basePrompt: late.basePrompt, styleID: "default", image: late.imageData, take: late.take, ticket: ticket)
        let saved = try #require(rows.first)
        let reopened = try LibraryStore(root: f.managed)
        let other = try #require(try await reopened.storyTurns(sessionID: id).first)
        let index = StoryImageGalleryIndex(try Archive.records(sessionID: id), sessionID: id)
        #expect(other.narration.contains("还在下"))
        #expect(index.match(scene(other, "gate")).versions.isEmpty)
        #expect(saved.take == late.take && saved.scene == frame)
        #expect(try Data(contentsOf: Archive.imageURL(for: saved)) == Data([0, 255, 1]))
        await #expect(throws: StoryCinemaIssue.stale) { try await draw() }
        let restored = try await service.selectStoryReply(0, sessionID: id, expected: other)
        #expect(index.match(scene(restored, "gate")).selected == saved.id)
        // Hold the only image slot, then change the swipe after admission.
        // Releasing a slot must recheck that exact request before the POST.
        let states = OSAllocatedUnfairLock(initialState: [Bool]())
        await #expect(throws: StoryCinemaIssue.stale) {
            try await limiter.run {
                try await draw { waiting in
                    states.withLock { $0.append(waiting) }
                    guard waiting else { return }
                    do { _ = try await service.selectStoryReply(1, sessionID: id, expected: restored) }
                    catch { Issue.record("Could not change the swipe while the render was queued") }
                    await limiter.setLimit(2)
                }
            }
        }
        let notifications = states.withLock { $0 }
        #expect(notifications == [true, false])
        #expect(await limiter.activeCount() == 0)
        let count = sends.withLock { $0 }
        #expect(count == 1)
        try await f.store.deleteStorySession(id: id)
        #expect(throws: Archive.Failure.deletedSession) {
            try Archive.append(sessionID: id, scene: frame, prompt: late.prompt, basePrompt: late.basePrompt,
                styleID: "default", image: late.imageData, take: late.take, ticket: ticket)
        }
        #expect(try Archive.records(sessionID: id).isEmpty)
    }

    @Test func committedEditsAndContinuationRecoverWithoutResending() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let cast = StoryCast(playerName: "Lee", characterName: "Anne", isPureTavern: true)
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Lee", premise: "",
            profile: cast.applying(to: .init()), title: "Harbor")
        let id = session.id
        defer { try? Archive.clear(sessionID: id) }
        let original = try await fixture.service.writeStoryMessage("多余字样。夜航。[img: private-moon]",
            kind: .assistant, session: session, after: nil)
        let oldCard = scene(original, "private-moon")
        let rows = try Archive.append(sessionID: id, scene: oldCard, prompt: "海上月",
            basePrompt: "private-moon", styleID: "default", image: Data("synthetic".utf8))
        let image = try #require(rows.first)
        let file = try Archive.imageURL(for: image)
        let indexURL = file.deletingLastPathComponent().appendingPathComponent("index.json")
        let healthy = try Data(contentsOf: indexURL)
        let broken = Data("unreadable fixture".utf8)
        try broken.write(to: indexURL, options: .atomic)

        let notices = OSAllocatedUnfairLock(initialState: [Source]())
        let token = NotificationCenter.default.addObserver(forName: Archive.didDeferReconciliation, object: nil,
                                                           queue: nil) { note in
            guard let edit = note.object as? Archive.Edit, edit.sessionID == id else { return }
            notices.withLock { $0.append(edit.current) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let revised = try await fixture.service.editStoryTurn(sessionID: id, turnID: original.id, action: nil,
            narration: "夜航。[img: private-moon]", expected: original)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id) == [1])
        #expect(!Archive.allowsAutomaticRender(sessionID: id, sequence: 1))
        #expect(Archive.allowsAutomaticRender(sessionID: id, sequence: 2))
        let sends = OSAllocatedUnfairLock(initialState: 0)
        let imageEndpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let revisedCard = scene(revised, "private-moon")
        await #expect(throws: CancellationError.self) {
            try await StoryCinemaShot.render(sessionID: id, scene: revisedCard, base: "private-moon",
                style: .builtInPresets[0], genre: .general, retake: .init(),
                configuration: .init(endpoint: imageEndpoint, model: "test"), automatic: true, fetch: { _ in
                    sends.withLock { $0 += 1 }
                    throw StoryModelTransportError.http(422)
                })
        }
        let sent = sends.withLock { $0 }
        #expect(sent == 0)
        #expect(throws: (any Error).self) { _ = try Archive.retryReconciliation(sessionID: id) }
        #expect(try Data(contentsOf: indexURL) == broken)

        let line: [String: Any] = ["name": "Anne", "text": "夜航归来。[img: private-moon]", "user": false,
                                   "extra": "{}", "data": "{}"]
        let input: [String: Any] = ["kind": "revise", "metadata": "{}", "lines": [line],
            "turn": revised.id.uuidString, "previous": revised.narration, "user": false, "swipe": 0]
        let data = try JSONSerialization.data(withJSONObject: input)
        let metadata = try await fixture.store.storyTavernMetadata(sessionID: id)
        let review = try await fixture.service.reviewPluginTranscript(body: data, session: session, expected: metadata,
            editable: StoryTavernChatProjection.editableOriginals([revised], session: session),
            hearingScope: StoryTavernChatProjection.scopeKey(session: session, turns: [revised]))
        let receipt = try await fixture.service.commitPluginTranscript(review)
        let clean = try #require(receipt.turns.last)
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let draft = try await fixture.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "",
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: options)
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let added = try await fixture.service.runConfirmedStoryGeneration(draft) { _, _ in
            requests.withLock { $0 += 1 }
            return "\n靠岸。[img: private-moon]"
        }
        let reopened = try LibraryStore(root: fixture.managed)
        #expect(try await reopened.storyTurns(sessionID: id) == [added])
        let observed = notices.withLock { $0 }
        #expect(observed == [Source(turn: revised), Source(turn: clean), Source(turn: added)])
        let recoveryURL = indexURL.deletingLastPathComponent().appendingPathComponent("pending-links.json")
        let pending = try String(contentsOf: recoveryURL, encoding: .utf8)
        #expect(!pending.contains("private-moon") && !pending.contains("夜航"))
        try healthy.write(to: indexURL, options: .atomic)
        #expect(try Archive.retryReconciliation(sessionID: id))
        #expect(try Archive.pendingReconciliationSequences(sessionID: id).isEmpty)
        #expect(try Archive.retryReconciliation(sessionID: id) == false)
        #expect(!FileManager.default.fileExists(atPath: recoveryURL.path))
        let recovered = try Archive.records(sessionID: id)
        #expect(recovered.count == 1 && recovered.first?.scene == oldCard)
        #expect(try Data(contentsOf: file) == Data("synthetic".utf8))
        let index = StoryImageGalleryIndex(recovered, sessionID: id)
        let retained = scene(added, "private-moon", count: 2)
        #expect(index.match(retained).selected == image.id)
        #expect(index.match(scene(clean, "private-moon")).selected == image.id)
        var automatic = StoryAutomaticIllustrations()
        automatic.allow(Source(turn: added), awaitingPrefix: true)
        let plan = try #require(StoryAutomaticIllustrations.Continuation(prefix: clean, saved: added))
        automatic.resume(plan)
        let redrawn = automatic.claim(retained, existing: index.match(retained), hasJob: false)
        #expect(!redrawn)
        let newShot = scene(added, "private-moon", index: 1, slot: "0-text-3", count: 2)
        let allowed = automatic.claim(newShot, existing: index.match(newShot), hasJob: false)
        #expect(allowed)
        let count = requests.withLock { $0 }
        #expect(count == 1)
    }

    @Test func deferredLinksStayScopedAndNeverReplaceNewChoices() throws {
        let root = try rootDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), child = UUID(), actor = UUID()
        let old = turn("旧文。[img: rain]", speaker: "甲", speakerID: actor)
        let next = turn(old.narration + "续篇。", speaker: "甲", speakerID: actor, swipe: 1)
        let alternate = turn(old.narration, speaker: "甲", speakerID: actor, swipe: 2)
        let stranger = turn(old.narration, speaker: "甲", speakerID: UUID())
        Archive.reconcileAfterCommit(from: old, prefix: old, to: next, sessionID: id, root: root)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root).isEmpty)
        let original = try draw(scene(old, "rain"), "原图", id, root)
        let other = try draw(scene(alternate, "rain"), "另一版", id, root)
        let unrelated = try draw(scene(stranger, "rain"), "同名", id, root)
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let indexURL = folder.appendingPathComponent("index.json")
        let healthy = try Data(contentsOf: indexURL)
        try Data("invalid".utf8).write(to: indexURL, options: .atomic)
        Archive.reconcileAfterCommit(from: old, to: old, sessionID: id, root: root)
        Archive.reconcileAfterCommit(from: old, to: turn("[img: other]", id: old.id, speaker: "甲", speakerID: actor),
                                     sessionID: id, root: root)
        Archive.reconcileAfterCommit(from: old, prefix: old, to: stranger, sessionID: id, root: root)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root).isEmpty)
        Archive.reconcileAfterCommit(from: old, prefix: old, to: next, sessionID: id, root: root)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root) == [6])
        #expect(try Archive.retryReconciliation(sessionID: child, root: root) == false)
        try healthy.write(to: indexURL, options: .atomic)
        let chosen = try draw(scene(next, "rain"), "玩家新选", id, root)
        try Archive.fork(from: id, to: child, through: 6, root: root)
        let inherited = try Archive.records(sessionID: child, root: root)
        let childIndex = StoryImageGalleryIndex(inherited, sessionID: child)
        #expect(childIndex.match(scene(next, "rain")).records.compactMap(\.sourceImageID) == [chosen.id, original.id])
        #expect(try Archive.pendingReconciliationSequences(sessionID: child, root: root).isEmpty)
        #expect(try Archive.retryReconciliation(sessionID: id, root: root))
        let restored = try Archive.records(sessionID: id, root: root)
        let lookup = StoryImageGalleryIndex(restored, sessionID: id)
        let match = lookup.match(scene(next, "rain"))
        #expect(match.versions == [chosen.id, original.id] && match.selected == chosen.id)
        #expect(match.records.filter(\.isSelected).map(\.id) == [chosen.id])
        #expect(lookup.match(scene(alternate, "rain")).versions == [other.id])
        #expect(lookup.match(scene(stranger, "rain")).versions == [unrelated.id])
        #expect(lookup.match(scene(old, "rain")).selected == original.id)

        // When the recovery path itself is inaccessible, retain the suffix
        // in this process without overwriting the obstruction or the index.
        let blocked = folder.appendingPathComponent("pending-links.json")
        let latest = turn(next.narration + "再见。", id: next.id, speaker: "甲", speakerID: actor, swipe: 1)
        let backup = try Data(contentsOf: indexURL)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        try Data("unavailable".utf8).write(to: indexURL, options: .atomic)
        Archive.reconcileAfterCommit(from: next, to: latest, sessionID: id, root: root)
        #expect(throws: (any Error).self) { _ = try Archive.pendingReconciliationSequences(sessionID: id, root: root) }
        #expect(!Archive.allowsAutomaticRender(sessionID: id, sequence: 7, root: root))
        #expect(Archive.allowsAutomaticRender(sessionID: child, sequence: 7, root: root))
        try backup.write(to: indexURL, options: .atomic)
        #expect(throws: (any Error).self) { _ = try Archive.retryReconciliation(sessionID: id, root: root) }
        #expect(try Archive.records(sessionID: id, root: root) == restored)
        try FileManager.default.removeItem(at: blocked)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root) == [6])
        #expect(Archive.allowsAutomaticRender(sessionID: id, sequence: 7, root: root))
        #expect(try Archive.retryReconciliation(sessionID: id, root: root))
        let updated = try Archive.records(sessionID: id, root: root)
        #expect(updated.first(where: { $0.id == chosen.id })?.displayScene == scene(latest, "rain"))

        // The gallery may come back before the journal. A second edit must
        // follow the first even though its source has no indexed card yet.
        let firstEdit = turn(latest.narration + "回城。", id: latest.id, speaker: "甲", speakerID: actor, swipe: 1)
        let lastEdit = turn(firstEdit.narration + "天亮。", id: latest.id, speaker: "甲", speakerID: actor, swipe: 1)
        let intactIndex = try Data(contentsOf: indexURL)
        try Data("index unavailable".utf8).write(to: indexURL, options: .atomic)
        Archive.reconcileAfterCommit(from: latest, to: firstEdit, sessionID: id, root: root)
        let intactLinks = try Data(contentsOf: blocked)
        try intactIndex.write(to: indexURL, options: .atomic)
        let unavailable = Data("pending file unavailable".utf8)
        try unavailable.write(to: blocked, options: .atomic)
        Archive.reconcileAfterCommit(from: firstEdit, to: lastEdit, sessionID: id, root: root)
        #expect(try Data(contentsOf: blocked) == unavailable)
        #expect(!Archive.allowsAutomaticRender(sessionID: id, sequence: 6, root: root))
        try intactLinks.write(to: blocked, options: .atomic)
        #expect(try Archive.retryReconciliation(sessionID: id, root: root))
        let recovered = try Archive.records(sessionID: id, root: root)
        let finalMatch = StoryImageGalleryIndex(recovered, sessionID: id).match(scene(lastEdit, "rain"))
        #expect(finalMatch.versions == [chosen.id, original.id] && finalMatch.selected == chosen.id)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root).isEmpty)

        try Data("invalid".utf8).write(to: indexURL, options: .atomic)
        Archive.reconcileAfterCommit(from: old, prefix: old, to: next, sessionID: id, root: root)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root) == [6])
        try Archive.clear(sessionID: id, root: root)
        Archive.reconcileAfterCommit(from: old, prefix: old, to: next, sessionID: id, root: root)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id, root: root).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try Archive.records(sessionID: child, root: root) == inherited)
    }

    @Test func generatedContinuationFollowsPluginEditsAndSwipeRestore() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let cast = StoryCast(playerName: "Lee", characterName: "Anne", isPureTavern: true)
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Lee", premise: "",
            profile: cast.applying(to: .init()), title: "Harbor")
        let id = session.id
        defer { try? Archive.clear(sessionID: id) }
        let original = try await fixture.service.writeStoryMessage("多余字样。\n夜航。[img: moon]",
            kind: .assistant, session: session, after: nil)
        let oldCard = scene(original, "moon")
        let first = try Archive.append(sessionID: id, scene: oldCard, prompt: "海上月",
            basePrompt: "moon", styleID: "default", image: Data("synthetic".utf8))
        let image = try #require(first.first)
        let line: [String: Any] = ["name": "Anne", "text": "夜航。[img: moon]", "user": false, "extra": "{}", "data": "{}"]
        let input: [String: Any] = ["kind": "revise", "metadata": "{}", "lines": [line],
            "turn": original.id.uuidString, "previous": original.narration, "user": false, "swipe": 0]
        let data = try JSONSerialization.data(withJSONObject: input)
        let metadata = try await fixture.store.storyTavernMetadata(sessionID: id)
        let review = try await fixture.service.reviewPluginTranscript(body: data, session: session, expected: metadata,
            editable: StoryTavernChatProjection.editableOriginals([original], session: session),
            hearingScope: StoryTavernChatProjection.scopeKey(session: session, turns: [original]))
        let receipt = try await fixture.service.commitPluginTranscript(review)
        let clean = try #require(receipt.turns.last)
        let linked = try #require(try Archive.records(sessionID: id).first)
        #expect(clean.id == original.id && linked.scene == oldCard && linked.displayScene == scene(clean, "moon"))

        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let draft = try await fixture.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "",
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: options)
        #expect(draft.illustrationPrefix == clean)
        let added = try await fixture.service.runConfirmedStoryGeneration(draft) { _, _ in "\n靠岸。[img: moon]" }
        let reopened = try LibraryStore(root: fixture.managed)
        let active = try await reopened.currentIllustrationSources(sessionID: id, sequences: [1])
        let continued = try Archive.records(sessionID: id)
        let retained = try #require(continued.first)
        let index = StoryImageGalleryIndex(continued, sessionID: id)
        let repeated = scene(added, "moon", index: 1, slot: "0-text-3", count: 2)
        #expect(continued.count == 1 && retained.id == image.id && retained.scene == oldCard)
        #expect(retained.presented(using: active).displayScene == scene(added, "moon", count: 2))
        #expect(index.match(repeated).hasPriorWork == false)
        let reverted = try await fixture.service.selectStoryReply(0, sessionID: id, expected: added)
        let back = try await reopened.currentIllustrationSources(sessionID: id, sequences: [1])
        #expect(reverted.narration == clean.narration && reverted.id != clean.id)
        #expect(index.match(scene(reverted, "moon")).selected == image.id)
        #expect(retained.presented(using: back).displayScene == scene(clean, "moon"))
        let stale = try await reopened.isCurrentIllustrationSource(Source(turn: added), sessionID: id)
        #expect(stale == false)
        let restored = try await fixture.service.selectStoryReply(1, sessionID: id, expected: reverted)
        #expect(index.match(scene(restored, "moon", count: 2)).selected == image.id)
        try await fixture.store.deleteStorySession(id: id)
    }
}
