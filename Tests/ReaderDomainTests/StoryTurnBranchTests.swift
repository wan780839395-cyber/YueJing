import CryptoKit
import Foundation
import GRDB
import Testing
@testable import ReaderDomain

struct StoryTurnBranchTests {
    private func room(_ f: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "访客", characterName: "门人", isPureTavern: true)
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                              profile: cast.applying(to: .init()), title: "夜行")
    }

    private func model() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline")
    }

    private func clear(_ id: UUID) {
        StoryHostPromptInjectionStore.save([], sessionID: id)
        StoryTavernScriptState.restore(nil, sessionID: id)
        StoryCharacterVisualStore.clear(sessionID: id)
        StoryContinuityLedgerStore.clear(sessionID: id)
        StoryDivergenceStore.clear(sessionID: id)
        StoryCinemaLocationStore.clear(sessionID: id)
        StoryWorldVisualStore.clear(sessionID: id)
        StoryWorldJournal.clear(id)
        try? StoryImageGalleryArchive.clear(sessionID: id)
    }

    /// Use the actual story writer. Each turn gets distinct evidence, script
    /// state and imagery without contacting a model or running a plugin.
    private func sevenTurns(_ f: EPUBLibraryFixture, in session: StorySession) async throws -> [StoryTurn] {
        let person = UUID()
        for (index, holder) in ["甲", "乙", "丙", "丁", "戊", "己", "庚"].enumerated() {
            let n = index + 1, label = "地点\(n)"
            let text = "\(holder)拿着钥匙。"
            var draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: index,
                action: "走到\(n)", configuration: model(), preset: nil)
            draft.pluginValues = ["last": label]
            draft.memoryWithoutSidecar = [.init(kind: "possession", subject: "钥匙", value: holder, evidence: text)]
            let turn = try await f.store.commitStoryGeneration(draft, text: text, variableUpdates: ["place": label],
                                                               toolState: draft.initialToolState)
            let metadata = try await f.store.storyTavernMetadata(sessionID: session.id)
            let note = try JSONEncoder().encode(["note_prompt": label])
            try await f.store.saveStoryTavernMetadata(note, replacing: metadata)
            StoryHostPromptInjectionStore.save([.init(id: "stage", content: label)], sessionID: session.id)
            StoryTavernScriptState.restore(try JSONEncoder().encode(["guide": ["position": label]]), sessionID: session.id)
            var actor = StoryCharacterVisualSheet(id: person, name: "门人", appearanceTokens: "装束\(n)", effectiveTurnIndex: n)
            actor.portrait.firstRequest = .pending
            actor.portrait.pendingSessionID = session.id
            StoryCharacterVisualStore.save([actor], sessionID: session.id)
            let prior = StoryWorldJournal.latest(session.id)
            var stage = StorySceneRecorder.Result()
            stage.location = label
            let world = StoryWorldFrame(turn: n, prior: prior, stage: stage, source: .init(turn: turn), settings: .init())
            try StoryWorldJournal.stage(world, sessionID: session.id, expected: prior?.cursor)
            StoryWorldJournal.publish(world.cursor, sessionID: session.id)
            let image = StoryIllustrationScene(source: .init(turn: turn), slot: "first", originalPrompt: "灯")
            _ = try StoryImageGalleryArchive.append(sessionID: session.id, scene: image, prompt: "画\(n)",
                                                     basePrompt: "灯", styleID: "ink", image: Data([UInt8(n)]))
        }
        return try await f.store.storyTurns(sessionID: session.id)
    }

    private func checkState(_ child: StorySession, at cutoff: Int, holder: String, store: LibraryStore) async throws {
        let label = "地点\(cutoff)"
        #expect(child.forkSequence == cutoff)
        #expect(try await store.exportStoryVariables(sessionID: child.id).values == ["place": label])
        let input = try await store.storyTavernConfiguration(for: child.id, request: .init())
        #expect(input.storedPluginValues?["last"] == label)
        let metadata = try await store.storyTavernMetadata(sessionID: child.id)
        let fields = try JSONDecoder().decode([String: String].self, from: metadata.json)
        #expect(fields["note_prompt"] == label)
        let scripts = try StoryTavernScriptState.decodedState(StoryTavernScriptState.snapshot(sessionID: child.id))
        #expect(scripts["guide"]?["position"] as? String == label)
        #expect(StoryHostPromptInjectionStore.load(sessionID: child.id).map(\.content) == [label])
        let actor = try #require(StoryCharacterVisualStore.load(sessionID: child.id).first)
        #expect(actor.appearanceTokens == "装束\(cutoff)")
        #expect(actor.portrait.firstRequest == .restored && actor.portrait.pendingSessionID == nil)
        let world = try #require(StoryWorldJournal.latest(child.id))
        #expect(world.cursor.turn == cutoff && world.state.location == label)
        #expect(StoryWorldJournal.latest(child.id, through: 2)?.state.location == "地点2")
        let memory = try await store.storyMemoryContext(sessionID: child.id, action: "问路", recentStart: 1)
        let facts = memory.entries.filter { $0.layer == .branchState }
        #expect(facts.map(\.sequence) == [cutoff])
        #expect(facts.first?.text.contains("钥匙：\(holder)") == true)
        let requests = await StoryTaskScheduler.shared.snapshot(sessionID: child.id, turn: nil)
        #expect(requests.entries.isEmpty)
    }

    @Test func turnActionsKeepTheOriginalAndRestoreTheConfirmedBoundaryAfterReopen() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clear(session.id) }
        let source = try await sevenTurns(f, in: session)
        let fifth = try #require(source.first { $0.sequence == 5 })
        let one = try await f.service.forkStory(applying: .deleteOnly, to: fifth, in: session, expectedTurns: source)
        defer { clear(one.id) }
        let cut = try await f.service.forkStory(applying: .deleteThroughLatest, to: fifth, in: session, expectedTurns: source)
        defer { clear(cut.id) }
        let next = try await f.service.forkStory(applying: .continueFromHere, to: fifth, in: session, expectedTurns: source)
        defer { clear(next.id) }
        let reopened = try LibraryStore(root: f.managed)
        let children = try await reopened.storySessions().filter { $0.parentSessionID == session.id }
        #expect(Set(children.map(\.id)) == Set([one.id, cut.id, next.id]))
        for (child, kept, stateTurn, holder) in [(one, [1, 2, 3, 4, 6, 7], 4, "丁"),
                                                (cut, [1, 2, 3, 4], 4, "丁"), (next, [1, 2, 3, 4, 5], 5, "戊")] {
            let saved = try await reopened.storyTurns(sessionID: child.id)
            let original = source.filter { kept.contains($0.sequence) }
            #expect(saved.map(\.sequence) == Array(1...kept.count))
            #expect(saved.map(\.action) == original.map(\.action))
            #expect(saved.map(\.narration) == original.map(\.narration))
            #expect(saved.allSatisfy { $0.messageKind == .pair })
            #expect(Set(saved.map(\.id)).isDisjoint(with: source.map(\.id)))
            let images = try StoryImageGalleryArchive.records(sessionID: child.id).sorted {
                ($0.scene?.source?.sequence ?? 0) < ($1.scene?.source?.sequence ?? 0)
            }
            #expect(images.compactMap(\.sourceSequence) == kept)
            #expect(images.compactMap { $0.scene?.source?.sequence } == saved.map(\.sequence))
            try await checkState(child, at: stateTurn, holder: holder, store: reopened)
        }

        // Rewind the retained suffix again: its synthetic frames must not
        // resurrect the discarded row's state or mutate the original.
        let trimmed = try await f.service.popLastStoryTurn(sessionID: one.id, expectedCount: 6)
        #expect(trimmed.sequence == 6)
        try await checkState(one, at: 4, holder: "丁", store: reopened)
        let draft = try await f.service.prepareStoryGeneration(session: next, expectedCount: 5, action: "另走一条路",
                                                               configuration: model(), preset: nil)
        let history = draft.messages.map(\.content).joined(separator: "\n")
        #expect(history.contains("戊拿着钥匙。"))
        #expect(!history.contains("己拿着钥匙。") && !history.contains("庚拿着钥匙。"))
        let sixth = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in
            Issue.record("A local branch triggered another request")
            throw CancellationError()
        }, completion: { _, bytes in
            #expect(bytes == draft.body)
            return "新的第六幕。"
        })
        #expect(sixth.sequence == 6 && sixth.narration == "新的第六幕。")
        #expect(try await reopened.storyTurns(sessionID: session.id) == source)
        #expect(StoryWorldJournal.latest(session.id)?.state.location == "地点7")
        #expect(try StoryImageGalleryArchive.records(sessionID: session.id).count == 7)
    }

    @Test func deletingAMiddleTurnKeepsSwipesAndAudienceWithoutReplayingFuturePluginData() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let input = #"""
        {"user_name":"旅人","character_name":"守卫","chat_metadata":{"note_prompt":"FUTURE","variables":{"path":"FUTURE"}}}
        {"name":"守卫","is_user":false,"mes":"城门未开。"}
        {"name":"旅人","is_user":true,"mes":"给出信物。"}
        {"name":"守卫","is_user":false,"mes":"门开了。","swipe_id":0,"swipes":["门开了。","门半开。"]}
        {"name":"系统","is_system":true,"is_user":false,"mes":"本地标记"}
        {"name":"旅人","is_user":true,"mes":"轻声问路。","variables":[{"seen":"FUTURE"}]}
        {"name":"守卫","is_user":false,"mes":"往南。","swipes":["往北。","往南。"],"swipe_id":1,"variables":[{"item":"FUTURE"},{"item":"FUTURE"}],"extra":{"pluginState":"FUTURE"}}
        """#
        let session = try await f.store.importStoryChat(StoryChatJSONL.inspect(Data(input.utf8)), title: "问路")
        defer { clear(session.id) }
        var plan = try await f.service.storyHearingPlan(for: session)
        let member = try #require(session.speakerID)
        let line = try #require(plan.lines.last { $0.isUser })
        plan.setHearing(.absent, for: member, at: line)
        let source = try await f.service.saveStoryHearing(plan)
        let target = try #require(source.first { $0.sequence == 2 })
        let child = try await f.service.forkStory(applying: .deleteOnly, to: target, in: session, expectedTurns: source)
        defer { clear(child.id) }
        let rows = try await f.store.storyTurns(sessionID: child.id)
        #expect(rows.map(\.messageKind) == [.assistant, .system, .pair])
        let tip = try #require(rows.last)
        #expect(tip.action == "轻声问路。" && tip.narration == "往南。")
        #expect(child.heardTurn(tip).userText == nil)
        let candidates = try await f.store.storyReplyCandidates(sessionID: child.id, expected: tip)
        #expect(candidates.map(\.narration) == ["往北。", "往南。"])
        #expect(candidates.map(\.selected) == [false, true])
        let other = try await f.service.selectStoryReply(0, sessionID: child.id, expected: tip)
        #expect(child.heardTurn(other).userText == nil)
        for reply in [tip, other] {
            #expect(reply.messageVariables(isUser: true).isEmpty)
            #expect(reply.messageVariables(isUser: false).isEmpty)
            #expect(reply.envelope?.originalReply == nil && reply.envelope?.originalUser == nil)
        }
        let saved = try await f.store.exportStoryChat(sessionID: child.id)
        let exported = String(decoding: saved, as: UTF8.self)
        #expect(!exported.contains("FUTURE") && !exported.contains("门半开。") && !exported.contains("给出信物。"))
        #expect(try await f.store.storyTurns(sessionID: session.id) == source)
        let original = try await f.store.exportStoryChat(sessionID: session.id)
        #expect(String(decoding: original, as: UTF8.self).contains("FUTURE"))
    }

    @Test func turnActionsHandleTheOpeningAndLatestButRejectAnEditedOrForeignSelection() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clear(session.id) }
        let first = try await f.service.writeStoryMessage("停步", kind: .user, session: session, after: nil)
        let last = try await f.service.writeStoryMessage("雨落。", kind: .narrator, session: session, after: first)
        let source = try await f.store.storyTurns(sessionID: session.id)
        let opening = try await f.service.forkStory(applying: .deleteThroughLatest, to: first, in: session, expectedTurns: source)
        defer { clear(opening.id) }
        #expect(opening.forkSequence == 0)
        #expect(try await f.store.storyTurns(sessionID: opening.id).isEmpty)
        let only = try await f.service.forkStory(applying: .deleteOnly, to: first, in: session, expectedTurns: source)
        defer { clear(only.id) }
        let remaining = try await f.store.storyTurns(sessionID: only.id)
        #expect(remaining.map(\.messageKind) == [.narrator])
        #expect(remaining.map(\.narration) == [last.narration])
        let full = try await f.service.forkStory(applying: .continueFromHere, to: last, in: session, expectedTurns: source)
        defer { clear(full.id) }
        #expect(full.forkSequence == 2)
        let foreign = try #require(try await f.store.storyTurns(sessionID: full.id).first)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.forkStory(applying: .deleteOnly, to: foreign, in: session, expectedTurns: source)
        }
        _ = try await f.service.editStoryTurn(sessionID: session.id, turnID: last.id, action: nil, narration: "雨停。", expected: last)
        for action in [StoryTurnBranchAction.deleteOnly, .deleteThroughLatest, .continueFromHere] {
            await #expect(throws: StoryTurnError.self) {
                try await f.service.forkStory(applying: action, to: first, in: session, expectedTurns: source)
            }
        }
        #expect(try await f.store.storySessions().count == 4)
        #expect(try await f.store.storyTurns(sessionID: session.id).last?.narration == "雨停。")
    }

    @Test func retainedLegacyPairRecognizesItsSelectedImageWithoutInventingASpeaker() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clear(session.id) }
        let first = try await f.store.playStoryTurn(sessionID: session.id, expectedCount: 0, action: "等候")
        let second = try await f.store.playStoryTurn(sessionID: session.id, expectedCount: 1, action: "提灯")
        let old = try await f.service.editStoryTurn(sessionID: session.id, turnID: second.id, action: nil,
                                                     narration: "灯亮了。[img: lantern]", expected: second)
        #expect(old.envelope == nil)
        func scene(_ turn: StoryTurn) -> StoryIllustrationScene {
            .init(source: .init(turn: turn), slot: "0-text-1", originalPrompt: "lantern", imageIndex: 0, promptCount: 1)
        }
        let rows = try StoryImageGalleryArchive.append(sessionID: session.id, scene: scene(old), prompt: "灯",
            basePrompt: "lantern", styleID: "ink", image: Data([4, 2]))
        let preferred = try #require(rows.first)
        _ = try StoryImageGalleryArchive.append(sessionID: session.id, scene: scene(old), prompt: "另一版",
            basePrompt: "lantern", styleID: "ink", image: Data([5, 1]), previousID: preferred.id)
        _ = try StoryImageGalleryArchive.select(preferred.id, sessionID: session.id, for: scene(old))
        let source = try await f.store.storyTurns(sessionID: session.id)
        let branch = try await f.service.forkStory(applying: .deleteOnly, to: first, in: session, expectedTurns: source)
        defer { clear(branch.id) }
        let reopened = try LibraryStore(root: f.managed)
        let copy = try #require(try await reopened.storyTurns(sessionID: branch.id).first)
        #expect(copy.id != old.id && copy.sequence == 1 && copy.envelope == nil)
        let childImages = try StoryImageGalleryArchive.records(sessionID: branch.id)
        let match = StoryImageGalleryIndex(childImages, sessionID: branch.id).match(scene(copy))
        let image = try #require(childImages.first { $0.id == match.selected })
        #expect(image.sourceImageID == preferred.id)
        #expect(try Data(contentsOf: StoryImageGalleryArchive.imageURL(for: image)) == Data([4, 2]))
    }

    @Test func retainedAlternativeOwnsItsActionAndOnlyTheChangedChatDropsTheOldJSONLIndex() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let digest = Data(SHA256.hash(data: Data("开门。".utf8))).base64EncodedString()
        let input = """
        {"user_name":"旅人","character_name":"守卫","chat_metadata":{"lastInContextMessageId":1,"integrity":"unchanged"}}
        {"name":"守卫","is_user":false,"mes":"旧问话。"}
        {"name":"守卫","is_user":false,"mes":"不开门。","swipe_id":0,"swipes":["不开门。","开门。"],"yuejing_swipe_context_v1":{"1":{"kind":"pair","speaker":"守卫","sha256":"\(digest)","user":{"name":"行者","mes":"交出令牌。","variables":[{"flag":"FUTURE"}]}}}}
        """
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(Data(input.utf8)), title: "守门")
        defer { clear(room.id) }
        let prior = try await f.store.storyTurns(sessionID: room.id)
        let first = try #require(prior.first)
        let last = try #require(prior.last)
        #expect(prior.count == 2 && last.messageKind == .assistant)
        let child = try await f.service.forkStory(applying: .deleteOnly, to: first, in: room, expectedTurns: prior)
        defer { clear(child.id) }
        let intact = try await f.service.forkStory(applying: .continueFromHere, to: last, in: room, expectedTurns: prior)
        defer { clear(intact.id) }
        let tip = try #require(try await f.store.storyTurns(sessionID: child.id).last)
        #expect(tip.narration == "不开门。" && tip.userText == nil)
        let other = try await f.service.selectStoryReply(1, sessionID: child.id, expected: tip)
        #expect(other.messageKind == .pair && other.action == "交出令牌。" && other.playerName == "行者")
        #expect(other.narration == "开门。" && other.messageVariables(isUser: true).isEmpty)
        for target in [room, child, intact] {
            let data = try await f.store.exportStoryChat(sessionID: target.id)
            let header = try #require(data.split(separator: 10).first)
            let fields = try StoryChatJSONL.object(Data(header))
            let metadata = try #require(fields["chat_metadata"] as? [String: Any])
            #expect(metadata["integrity"] as? String == "unchanged")
            if target.id == child.id {
                #expect(metadata["lastInContextMessageId"] == nil)
            } else {
                #expect(metadata["lastInContextMessageId"] as? Int == 1)
            }
        }
    }

    @Test func rewindingUsesTheCurrentPureTavernChoiceWithoutMovingLaterPeopleIntoAnOlderFrame() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let roster = StoryCast(playerName: "旅人", characterName: "门人", isPureTavern: false)
        let parent = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                                                   profile: roster.applying(to: .init()), title: "溪岸")
        defer { clear(parent.id) }
        let first = try await f.store.playStoryTurn(sessionID: parent.id, expectedCount: 0, action: "叩门")
        _ = try await f.store.playStoryTurn(sessionID: parent.id, expectedCount: 1, action: "入城")
        var later = StoryCast(session: parent)
        later.isPureTavern = true
        later.add(StoryCastMember(name: "城主"))
        let changed = try await f.service.updateStoryCast(later, expected: parent)
        let turns = try await f.store.storyTurns(sessionID: parent.id)
        let child = try await f.service.forkStory(applying: .continueFromHere, to: first, in: changed, expectedTurns: turns)
        defer { clear(child.id) }
        let reopened = try LibraryStore(root: f.managed)
        let saved = try #require(try await reopened.storySessions().first { $0.id == child.id })
        #expect(saved.isPureTavern)
        #expect(saved.profile?.cast?.members.map(\.id) == roster.members.map(\.id))

        let current = String(decoding: try JSONEncoder().encode(later.applying(to: .init())), as: UTF8.self)
        let json = try #require(try StoryBranchAccess.restoring(nil, current: current, standalone: false))
        let old = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(json.utf8))
        #expect(old.cast == nil && old.tavernCard == nil && old.pureTavernPreference == true)
        #expect(try StoryBranchAccess.restoring(nil, current: current, standalone: true) == nil)
        later.isPureTavern = false
        let withEnhancements = String(decoding: try JSONEncoder().encode(later.applying(to: .init())), as: UTF8.self)
        let older = try #require(try StoryBranchAccess.restoring(nil, current: withEnhancements, standalone: true))
        let restored = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(older.utf8))
        #expect(restored.pureTavernPreference == false && restored.cast == nil)
    }

    @Test func failedSuffixPublicationRollsBackTheWholeBranchAndReleasesTheSource() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clear(session.id) }
        let first = try await f.service.writeStoryMessage("出发", kind: .user, session: session, after: nil)
        let target = try await f.service.writeStoryMessage("落雨。", kind: .assistant, session: session, after: first)
        _ = try await f.service.writeStoryMessage("入夜。", kind: .narrator, session: session, after: target)
        let source = try await f.store.storyTurns(sessionID: session.id)
        let queue = try DatabaseQueue(path: f.managed.appendingPathComponent("library.sqlite").path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_suffix BEFORE INSERT ON storyTurns
                WHEN NEW.sequence=2 AND NEW.narration='入夜。'
                BEGIN SELECT RAISE(ABORT,'synthetic suffix failure'); END
                """)
        }
        await #expect(throws: StoryTurnError.self) {
            try await f.service.forkStory(applying: .deleteOnly, to: target, in: session, expectedTurns: source)
        }
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.storySessions().map(\.id) == [session.id])
        #expect(try await reopened.storyTurns(sessionID: session.id) == source)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER reject_suffix") }
        let retry = try await f.service.forkStory(applying: .deleteOnly, to: target, in: session, expectedTurns: source)
        defer { clear(retry.id) }
        #expect(try await reopened.storyTurns(sessionID: retry.id).map(\.narration) == ["", "入夜。"])
    }
}
