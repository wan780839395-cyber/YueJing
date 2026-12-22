import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldBookAccessTests {
    private func start(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        var cast = StoryCast(playerName: "Player", characterName: "Kai")
        cast.members[0].card.sourceID = "first"
        cast.members[0].card.description = "card-specific-description"
        cast.members[0].card.systemPrompt = "card-specific-system"
        cast.add(.init(name: "Kai"))
        return try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                      premise: "", profile: cast.applying(to: .init()))
    }

    private func timed(_ owner: StoryWorldBook.Owner, _ session: StorySession,
                       text: String = "owner-specific-body", id: String = UUID().uuidString) -> StoryWorldBookRecord {
        var entry = StoryWorldBookRecord(id: id, sessionID: owner.isGlobal ? nil : session.id,
                                         content: text, constant: true)
        var trigger = StoryWorldBook.Triggers()
        trigger.sticky = 4
        trigger.assignOwner(owner)
        entry.triggers = trigger
        return entry
    }

    private func prepare(_ f: EPUBLibraryFixture, _ session: StorySession,
                         replacing turn: StoryTurn? = nil, type: StoryGenerationType = .normal) async throws -> StoryGenerationDraft {
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        var options = StoryTavernConfiguration()
        options.illustrationMode = .off
        options.generationType = type
        let action = type == .continue || turn?.messageKind == .narrator ? "" : turn?.action ?? "step"
        return try await f.service.prepareStoryGeneration(session: session, expectedCount: turn?.sequence ?? 0,
            action: action, configuration: .init(endpoint: endpoint, model: "fixture"), tavern: options,
            replacingLatestTurnID: turn?.id)
    }

    private func rejectBeforeRequest(_ draft: StoryGenerationDraft, using f: EPUBLibraryFixture) async {
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
                Issue.record("The revoked snapshot reached transport")
                return "must not be saved"
            }
        }
    }

    @Test func revocationBeforeSendRejectsReassignmentDisableDeleteAndNewPrivateScope() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await start(f)
        let cast = StoryCast(session: room)
        let owned = timed(.speaker(cast.members[0].id), room)
        try await f.service.saveOwnedStoryWorldBookEntry(owned, replacing: nil, in: room.id)
        let first = try await prepare(f, room)
        #expect(first.worldBookActivations == [owned.id])
        let other = timed(.speaker(cast.members[1].id), room, id: owned.id)
        try await f.service.saveOwnedStoryWorldBookEntry(other, replacing: owned, in: room.id)
        await rejectBeforeRequest(first, using: f)
        try await f.service.saveOwnedStoryWorldBookEntry(owned, replacing: other, in: room.id)
        let second = try await prepare(f, room)
        var disabled = owned
        disabled.enabled = false
        try await f.service.saveOwnedStoryWorldBookEntry(disabled, replacing: owned, in: room.id)
        await rejectBeforeRequest(second, using: f)
        try await f.service.saveOwnedStoryWorldBookEntry(owned, replacing: disabled, in: room.id)
        let third = try await prepare(f, room)
        try await f.store.deleteStoryWorldBookEntry(id: owned.id)
        await rejectBeforeRequest(third, using: f)
        let publicRow = timed(.session, room)
        try await f.service.saveOwnedStoryWorldBookEntry(publicRow, replacing: nil, in: room.id)
        let fourth = try await prepare(f, room)
        let restricted = timed(.persona(cast.personaID), room, id: publicRow.id)
        try await f.service.saveOwnedStoryWorldBookEntry(restricted, replacing: publicRow, in: room.id)
        await rejectBeforeRequest(fourth, using: f)
        let shared = timed(.global, room, text: "global")
        try await f.service.saveOwnedStoryWorldBookEntry(shared, replacing: nil, in: room.id)
        let fifth = try await prepare(f, room)
        let moved = timed(.speaker(cast.members[1].id), room, text: shared.content, id: shared.id)
        try await f.service.saveOwnedStoryWorldBookEntry(moved, replacing: shared, in: room.id)
        await rejectBeforeRequest(fifth, using: f)
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
        let config = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(config.worldBook.lastActivation.isEmpty)
    }

    @Test func inFlightRebindCannotWriteReplyOrArmAnotherMembersTimer() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await start(f)
        let cast = StoryCast(session: room)
        let a = timed(.speaker(cast.members[0].id), room)
        let b = timed(.speaker(cast.members[1].id), room, id: a.id)
        try await f.service.saveOwnedStoryWorldBookEntry(a, replacing: nil, in: room.id)
        let preview = try await prepare(f, room)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(preview) { _, _ in
                try await f.store.saveOwnedStoryWorldBookEntry(b, replacing: a, in: room.id)
                return "late reply"
            }
        }
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.storyTurns(sessionID: room.id).isEmpty)
        #expect(try await reopened.storyWorldBookEntries(sessionID: room.id) == [b])
        let after = try await reopened.storyTavernConfiguration(for: room.id, request: .init())
        #expect(after.worldBook.lastActivation.isEmpty)
        var switched = cast
        switched.speakerID = cast.members[1].id
        let second = try await f.service.updateStoryCast(switched, expected: room)
        let approved = try await prepare(f, second)
        let turn = try await f.service.runConfirmedStoryGeneration(approved) { _, _ in "B replies" }
        #expect(turn.speakerID == switched.speakerID)
        let active = try await reopened.storyTavernConfiguration(for: room.id, request: .init())
        #expect(active.worldBook.lastActivation == [b.id: 1])
        try await f.service.saveOwnedStoryWorldBookEntry(a, replacing: b, in: room.id)
        let reset = try await reopened.storyTavernConfiguration(for: room.id, request: .init())
        #expect(reset.worldBook.lastActivation.isEmpty)
    }

    @Test func unrelatedEditsAndHiddenDeletionPreserveAlreadyReviewedInput() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await start(f)
        let cast = StoryCast(session: room)
        let current = timed(.sharedCard("first"), room)
        let hidden = timed(.speaker(cast.members[1].id), room, text: "not-visible")
        let publicRow = timed(.global, room, text: "global")
        for row in [current, hidden, publicRow] {
            try await f.service.saveOwnedStoryWorldBookEntry(row, replacing: nil, in: room.id)
        }
        let draft = try await prepare(f, room)
        #expect(draft.worldBookActivations == [current.id, publicRow.id])
        try await f.store.deleteStoryWorldBookEntry(id: hidden.id)
        var edited = publicRow
        edited.content = "edited after preview"
        try await f.service.saveOwnedStoryWorldBookEntry(edited, replacing: publicRow, in: room.id)
        let added = timed(.session, room, text: "new")
        try await f.service.saveOwnedStoryWorldBookEntry(added, replacing: nil, in: room.id)
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "approved" }
        let result = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(result.worldBook.lastActivation == [current.id: 1, publicRow.id: 1])
        #expect(result.storedWorldBookEntries == [current, edited, added])
    }

    @Test func rerollUsesHistoricalDefinitionButConcurrentChecksUseTheLiveTip() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await start(f)
        let cast = StoryCast(session: room)
        let historical = timed(.speaker(cast.members[0].id), room, text: "pre-turn")
        try await f.service.saveOwnedStoryWorldBookEntry(historical, replacing: nil, in: room.id)
        let initial = try await prepare(f, room)
        let first = try await f.service.runConfirmedStoryGeneration(initial) { _, _ in "original" }
        let latest = timed(.speaker(cast.members[0].id), room, text: "post-turn", id: historical.id)
        try await f.service.saveOwnedStoryWorldBookEntry(latest, replacing: historical, in: room.id)
        let trial = try await f.service.storyWorldBookTrial(sessionID: room.id, action: first.action,
                                                            generationType: .regenerate, tokenBudget: nil)
        #expect(trial.usesTurnPrefix && trial.entries == [historical])
        let continuing = try await f.service.storyWorldBookTrial(sessionID: room.id, action: "",
                                                                 generationType: .continue, tokenBudget: nil)
        #expect(!continuing.usesTurnPrefix && continuing.entries == [latest])
        let replacement = try await prepare(f, room, replacing: first, type: .regenerate)
        #expect(replacement.initialToolState.originals[historical.id] == historical)
        let alternate = try await f.service.runConfirmedStoryGeneration(replacement) { _, _ in "alternate" }
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == [historical])
        let restored = try await f.service.selectStoryReply(0, sessionID: room.id, expected: alternate)
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == [latest])
        let stale = try await prepare(f, room, replacing: restored, type: .regenerate)
        let reassigned = timed(.speaker(cast.members[1].id), room, text: "post-turn", id: historical.id)
        try await f.service.saveOwnedStoryWorldBookEntry(reassigned, replacing: latest, in: room.id)
        await rejectBeforeRequest(stale, using: f)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [restored])
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == [reassigned])
        let result = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(result.worldBook.lastActivation.isEmpty)
        // Reopening an old candidate must not grant the original owner the
        // pre-transfer body, or give the new owner the original sticky timer.
        let revisited = try await prepare(f, room, replacing: restored, type: .regenerate)
        #expect(revisited.initialToolState.originals[historical.id] == nil)
        #expect(revisited.worldBookActivations.isEmpty && revisited.pluginAttempt.context.worldBookEntries.isEmpty)
        let candidate = try await f.service.selectStoryReply(1, sessionID: room.id, expected: restored)
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == [reassigned])
        let switched = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(switched.worldBook.lastActivation.isEmpty)
        let rerolled = try await prepare(f, room, replacing: candidate, type: .regenerate)
        _ = try await f.service.runConfirmedStoryGeneration(rerolled) { _, _ in "new reply" }
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == [reassigned])
        let after = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(after.worldBook.lastActivation.isEmpty)
    }

    @Test func narratorRewriteAndContinuationExcludeMemberAndCardAccess() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await start(f)
        let cast = StoryCast(session: room)
        let member = timed(.speaker(cast.members[0].id), room)
        let card = timed(.sharedCard("first"), room, text: "card-specific-body")
        let player = timed(.persona(cast.personaID), room, text: "player-specific-body")
        for row in [member, card, player] {
            try await f.service.saveOwnedStoryWorldBookEntry(row, replacing: nil, in: room.id)
        }
        let tip = try await f.service.writeStoryMessage("Clouds", kind: .narrator, session: room, after: nil)
        for mode in [StoryGenerationType.regenerate, .continue] {
            let draft = try await prepare(f, room, replacing: tip, type: mode)
            #expect(draft.speakingSession.isNarratorGeneration && draft.speakingSession.speakerCard == nil)
            #expect(draft.worldBookActivations == [player.id])
            #expect(draft.pluginAttempt.context.worldBookEntries.map(\.content) == [player.content])
            let trial = try await f.service.previewStoryWorldBook(sessionID: room.id, action: "", generationType: mode,
                                                                  tokenBudget: nil)
            #expect(Set(trial.filter(\.outsideOwner).compactMap(\.recordID)) == [member.id, card.id])
            let main = StoryPresetEntry(identifier: "main", role: "system", enabled: true,
                                        content: "original instruction", isHistory: false)
            #expect(main.resolvedTemplate(for: draft.speakingSession).text == main.content)
            let task = StoryPresetScheduledTask(id: "sample", name: "test", commands: "", interval: 1,
                floorType: "all", triggerTiming: "any_message", disabled: false, buttonActivated: false,
                autoEnabled: false, extractRegex: "", scaffold: [.init(role: "system", text: "{{description}}:{$worldInfo}")],
                includeWorldInfo: true)
            let messages = StoryPresetTaskRunner.buildMessages(for: task, session: draft.speakingSession,
                profile: cast.applying(to: .init()), turns: [tip], worldBookEntries: [member, card, player], variables: [:])
            #expect(messages.map(\.content) == [":" + player.content])
        }
    }
}
