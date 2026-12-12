import Foundation
import Testing
@testable import ReaderDomain

struct StoryPluginTranscriptTests {
    private func branch(_ f: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "Lee", characterName: "Anne", isPureTavern: true)
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "Lee", premise: "",
            profile: cast.applying(to: .init()), title: "Field notes")
    }

    private func line(_ text: String, user: Bool = false, extra: String = "{}", data: String = "{}") -> [String: Any] {
        ["text": text, "name": user ? "Lee" : "Anne", "user": user, "extra": extra, "data": data]
    }

    private func review(_ f: EPUBLibraryFixture, _ session: StorySession, lines: [[String: Any]],
                        last: StoryTurn? = nil, metadata: String = "{}", variables: [[String: Any]]? = nil,
                        baseline: [String: String]? = nil) async throws -> StoryPluginTranscriptReview {
        let turns = try await f.store.storyTurns(sessionID: session.id)
        var input: [String: Any] = ["metadata": metadata, "lines": lines, "kind": "append"]
        if let variables { input["variables"] = variables }
        if let last {
            input["kind"] = lines.isEmpty ? "remove" : "revise"
            input["turn"] = last.id.uuidString
            input["user"] = last.assistantText == nil
            input["previous"] = last.assistantText ?? last.action
            input["swipe"] = 0
        }
        let body = try JSONSerialization.data(withJSONObject: input)
        let expected = try await f.store.storyTavernMetadata(sessionID: session.id)
        return try await f.service.reviewPluginTranscript(body: body, session: session, expected: expected,
            editable: StoryTavernChatProjection.editableOriginals(turns, session: session),
            hearingScope: StoryTavernChatProjection.scopeKey(session: session, turns: turns),
            expectedVariables: baseline)
    }

    @Test func reviewedAppendCommitsOnlyApprovedChatVariablesTogetherWithTheMessage() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let original = ["points": "before", "obsolete": "marker", "untouched": "out-of-scope"]
        try await f.service.importStoryVariables(.init(sessionID: session.id, values: original))
        let edits: [[String: Any]] = [
            ["key": "points", "remove": false, "value": "updated"],
            ["key": "obsolete", "remove": true],
            ["key": "flags", "remove": false, "value": #"{"ready":true}"#]
        ]
        var timestamped = line("once")
        timestamped["numericDate"] = 1_700_000_000_000
        let pending = try await review(f, session, lines: [timestamped], metadata: #"{"label":"new"}"#,
                                       variables: edits, baseline: original)
        #expect(pending.changesVariables && pending.message.contains("before") && pending.message.contains("updated"))
        #expect(pending.message.contains("marker") && !pending.message.contains("out-of-scope"))
        let before = try await f.store.pluginTranscriptSnapshot(session)
        #expect(before.variables == original && before.turns.isEmpty)
        let receipt = try await f.service.commitPluginTranscript(pending)
        let reopened = try LibraryStore(root: f.managed)
        let after = try await reopened.pluginTranscriptSnapshot(session)
        #expect(after.variables == ["points": "updated", "flags": #"{"ready":true}"#, "untouched": "out-of-scope"])
        #expect(after.variables == receipt.variables && after.turns == receipt.turns && receipt.turns.count == 1)
        #expect(after.metadata == receipt.metadata && String(decoding: after.metadata.json, as: UTF8.self).contains("new"))
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(receipt.chatJSON.utf8)) as? [[String: Any]])
        let sent = try #require(rows.last?["send_date"] as? NSNumber)
        #expect(sent.int64Value == 1_700_000_000_000)
    }

    @Test func staleProtectedOrDuplicateChatVariableEditsCannotPublishAnyPartOfAnAppend() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let valid: [String: Any] = ["key": "points", "remove": false, "value": "updated"]
        let bad: [[[String: Any]]] = [
            [valid, valid],
            [["key": "flags", "remove": false, "value": #"{"headers":{"untrusted":true}}"#]],
            [["key": "password", "remove": false, "value": "untrusted"]],
            [["key": "points", "remove": true, "value": "unexpected"]]
        ]
        for edits in bad {
            await #expect(throws: StoryTurnError.invalidAction) {
                try await review(f, session, lines: [line("refused")], variables: edits, baseline: [:])
            }
        }
        await #expect(throws: StoryTurnError.staleCount) {
            try await review(f, session, lines: [line("no native snapshot")], variables: [valid])
        }
        let pending = try await review(f, session, lines: [line("blocked")], metadata: #"{"label":"blocked"}"#,
                                       variables: [valid], baseline: [:])
        try await f.service.importStoryVariables(.init(sessionID: session.id, values: ["points": "other"]))
        await #expect(throws: StoryTurnError.staleCount) { try await f.service.commitPluginTranscript(pending) }
        await #expect(throws: StoryTurnError.staleCount) {
            try await review(f, session, lines: [line("wrong baseline")], variables: [valid], baseline: [:])
        }
        let after = try await f.store.pluginTranscriptSnapshot(session)
        #expect(after.turns.isEmpty && after.variables == ["points": "other"] && after.metadata.json == Data("{}".utf8))
    }

    @Test func reviewDoesNotPublishAndAcceptedRowsKeepNamesVariablesAndOpaqueFieldsOnReopen() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let pending = try await review(f, session, lines: [
            line("hello", user: true), line("parcel", extra: #"{"receipt":{"sequence":7}}"#, data: #"{"color":"red"}"#)
        ], metadata: #"{"tainted":true}"#)
        #expect(pending.message.contains("parcel") && pending.message.contains("receipt"))
        let before = try await f.store.storyTurns(sessionID: session.id)
        #expect(before.isEmpty)
        let saved = try await f.service.commitPluginTranscript(pending)
        #expect(saved.turns.map(\.messageKind) == [.user, .assistant])
        #expect(saved.turns.map(\.sequence) == [1, 2])
        let last = try #require(saved.turns.last)
        #expect(saved.metadata.tipID == last.id && saved.editable[last.id] == last)
        #expect(last.speakerName == "Anne" && last.envelope?.pluginAuthored == true)
        #expect(last.messageVariables(isUser: false)["color"] as? String == "red")
        let reopened = try LibraryStore(root: f.managed)
        let reread = try await reopened.pluginTranscriptSnapshot(session)
        #expect(reread.turns == saved.turns && reread.metadata == saved.metadata)
        #expect(saved.chatJSON.contains("receipt") && !saved.chatJSON.contains("pluginAuthored"))
        let metadata = try StoryChatJSONL.object(reread.metadata.json)
        #expect(metadata["tainted"] as? Bool == true)
        await #expect(throws: StoryTurnError.staleCount) { try await f.service.commitPluginTranscript(pending) }
    }

    @Test func latestPluginRevisionAndSinglePopAdvanceTheTipWithoutASecondUserRow() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let append = try await review(f, session, lines: [line("message", user: true), line("first")])
        let saved = try await f.service.commitPluginTranscript(append)
        let last = try #require(saved.turns.last)
        let edit = try await review(f, session, lines: [line("second", extra: #"{"revision":2}"#)], last: last)
        let changed = try await f.service.commitPluginTranscript(edit)
        let current = try #require(changed.turns.last)
        #expect(last.id == current.id && current.narration == "second")
        #expect(changed.chatJSON.contains("revision"))
        let remove = try await review(f, session, lines: [], last: current, metadata: #"{"history":"shorter"}"#)
        let removed = try await f.service.commitPluginTranscript(remove)
        #expect(removed.turns == [saved.turns[0]])
        #expect(removed.metadata.tipID == saved.turns[0].id && !removed.chatJSON.contains("second"))
        let next = try await f.service.writeStoryMessage("after", kind: .assistant, session: session, after: saved.turns[0])
        #expect(next.sequence == 2)
        try await verifyLiveSummaryInvalidation(f)
    }

    private func verifyLiveSummaryInvalidation(_ f: EPUBLibraryFixture) async throws {
        struct Summary: StoryRecurringTask {
            func summary(for turn: StoryTurn, sessionID: UUID) async -> String? { "stale-draft" }
        }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "Lee", premise: "")
        let endpoint = try #require(URL(string: "https://example.invalid/v1/chat/completions"))
        var tavern = StoryTavernConfiguration()
        tavern.plugins = [StoryRecurringTaskPlugin(every: 1, enabled: true, task: Summary())]
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "Ask",
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: tavern)
        let generated = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "Reply" }
        #expect(await f.service.storySummaryDrafts(sessionID: session.id).map(\.text) == ["stale-draft"])
        let json = StoryTavernChatProjection.json(turns: [generated], name1: session.playerName, name2: session.characterName)
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        let row = try #require(rows.last)
        var fields = try #require(row["extra"] as? [String: Any])
        fields["note"] = 1
        let extra = String(decoding: try StoryChatJSONL.bytes(fields), as: UTF8.self)
        var original = line(generated.narration, extra: extra)
        original["name"] = row["name"]
        let extraOnly = try await review(f, session, lines: [original], last: generated)
        let kept = try await f.service.commitPluginTranscript(extraOnly)
        #expect(await f.service.storySummaryDrafts(sessionID: session.id).map(\.text) == ["stale-draft"])
        let tip = try #require(kept.turns.last)
        original["text"] = "Rewritten"
        let rewrite = try await review(f, session, lines: [original], last: tip)
        let edited = try await f.service.commitPluginTranscript(rewrite)
        #expect(edited.turns.last?.id == generated.id)
        #expect(try await f.service.tavernSummary(sessionID: session.id, turns: edited.turns).isEmpty)
        let next = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "Ask again",
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: tavern)
        _ = try await f.service.runConfirmedStoryGeneration(next) { _, _ in "Second reply" }
        let append = try await review(f, session, lines: [line("first")])
        let saved = try await f.service.commitPluginTranscript(append)
        let last = try #require(saved.turns.last)
        #expect(await f.service.storySummaryDrafts(sessionID: session.id).map(\.text) == ["stale-draft"])
        let remove = try await review(f, session, lines: [], last: last)
        _ = try await f.service.commitPluginTranscript(remove)
        #expect(await f.service.storySummaryDrafts(sessionID: session.id).isEmpty)
    }

    @Test func rejectedPayloadAndChangedMetadataLeaveNoPartialRowsOrSideEffects() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        for bad in [line("  "), line("wrong", extra: #"{"authorization":"untrusted"}"#), line("bad data", data: "[]")] {
            await #expect(throws: StoryTurnError.invalidAction) {
                try await review(f, session, lines: [line("valid"), bad])
            }
        }
        await #expect(throws: StoryTurnError.invalidAction) {
            try await review(f, session, lines: [line("text")], metadata: #"{"world_info":"other"}"#)
        }
        let pending = try await review(f, session, lines: [line("first"), line("second")])
        let tip = try await f.store.storyTavernMetadata(sessionID: session.id)
        let updated = try await f.store.saveStoryTavernMetadata(Data(#"{"later":true}"#.utf8), replacing: tip)
        await #expect(throws: StoryTurnError.staleCount) { try await f.service.commitPluginTranscript(pending) }
        let snapshot = try await f.store.pluginTranscriptSnapshot(session)
        #expect(snapshot.turns.isEmpty && snapshot.metadata == updated)
    }

    @Test func ordinaryAndHiddenMessagesCannotBePoppedOrReadFromAStalePage() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let original = try await f.service.writeStoryMessage("original", kind: .assistant, session: session, after: nil)
        await #expect(throws: StoryTurnError.invalidAction) { try await review(f, session, lines: [], last: original) }
        let before = try await f.store.pluginTranscriptSnapshot(session)
        let pending = try await review(f, session, lines: [line("proposed")])
        let hidden = try await f.service.writeStoryMessage("hidden-marker", kind: .system, session: session, after: original)
        await #expect(throws: StoryTurnError.staleCount) { try await f.service.commitPluginTranscript(pending) }
        await #expect(throws: StoryTurnError.staleCount) { try await review(f, session, lines: [], last: original) }
        let scope = StoryTavernChatProjection.scopeKey(session: session, turns: [original, hidden])
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.service.readPluginTranscript(session: session, expected: before.metadata,
                editable: [original.id: original], hearingScope: scope)
        }
        let current = try await f.store.storyTavernMetadata(sessionID: session.id)
        let read = try await f.service.readPluginTranscript(session: session, expected: current,
            editable: [original.id: original], hearingScope: scope)
        #expect(read.chatJSON.contains("original") && !read.chatJSON.contains("hidden-marker"))
        #expect(read.editable.count == 1 && read.turns.count == 2)
    }

    @Test func aSameTipEditAndUndoStillInvalidateThePendingReview() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await branch(f)
        let original = try await f.service.writeStoryMessage("before", kind: .assistant, session: session, after: nil)
        let pending = try await review(f, session, lines: [line("plugin")])
        let interim = try await f.service.editStoryTurn(sessionID: session.id, turnID: original.id,
            action: nil, narration: "other", expected: original)
        let restored = try await f.service.editStoryTurn(sessionID: session.id, turnID: original.id,
            action: nil, narration: "before", expected: interim)
        #expect(restored == original)
        await #expect(throws: StoryTurnError.staleCount) { try await f.service.commitPluginTranscript(pending) }
    }

    @Test func pluginContinuationReviewsOnceAndKeepsTheCurrentSwipeAndRecoverableOriginal() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await branch(f)
        let original = try await f.service.writeStoryMessage("The die", kind: .assistant, session: room, after: nil)
        let patch: [String: Any] = ["turn": original.id.uuidString, "swipe": 0, "previous": "The die",
            "text": "The die shows 14.", "extra": #"{"roll":{"result":14}}"#]
        let proposed = String(decoding: try StoryChatJSONL.bytes(patch), as: UTF8.self)
        let overlay = try StoryPluginContinuation(session: room, last: original, proposed: proposed)
        #expect(overlay.review?.contains("14") == true)
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        options.pluginContinuation = overlay
        let endpoint = try #require(URL(string: "https://example.invalid/v1/chat/completions"))
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "",
            configuration: .init(endpoint: endpoint, model: "local"), tavern: options)
        #expect(draft.messages.contains { $0.content.contains("The die shows 14.") })
        #expect(try await f.store.storyTurns(sessionID: room.id) == [original])
        let result = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in " The door opens." }
        #expect(result.id != original.id && result.narration.hasPrefix("The die shows 14."))
        #expect(result.narration.hasSuffix("The door opens.") && result.envelope?.swipeIndex == 0)
        let choices = try await f.store.storyReplyCandidates(sessionID: room.id, expected: result)
        #expect(choices.map(\.selected) == [true, false])
        let active = try await f.store.pluginTranscriptSnapshot(room)
        #expect(try active.receipt().chatJSON.contains("roll"))
        let prior = try await f.service.selectStoryReply(1, sessionID: room.id, expected: result)
        #expect(prior.narration == "The die" && prior.envelope?.swipeIndex == 1)
        let reopened = try LibraryStore(root: f.managed)
        let earlier = try await reopened.pluginTranscriptSnapshot(room)
        #expect(try !earlier.receipt().chatJSON.contains("roll"))
        let document = try await reopened.exportStoryChat(sessionID: room.id)
        let roundTrip = try StoryChatJSONL.inspect(document)
        #expect(roundTrip.alternateCount == 1)
    }

    @Test func ordinaryReplyCanCarryReviewedExtrasWithoutGrantingPluginDeletionRights() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await branch(f)
        let original = try await f.service.writeStoryMessage("Before", kind: .assistant, session: room, after: nil)
        let pending = try await review(f, room, lines: [line("After", extra: #"{"roll":12}"#)], last: original)
        #expect(pending.message.contains("roll"))
        let receipt = try await f.service.commitPluginTranscript(pending)
        let updated = try #require(receipt.turns.last)
        #expect(updated.narration == "After" && receipt.chatJSON.contains("roll"))
        #expect(updated.envelope?.pluginAuthored != true)
        await #expect(throws: StoryTurnError.invalidAction) { try await review(f, room, lines: [], last: updated) }
        await #expect(throws: StoryTurnError.invalidAction) {
            try await review(f, room, lines: [line("After", extra: #"{"model":"swap"}"#)], last: updated)
        }
    }

    @Test func continuationOverlayPreservesPrivateImportedFieldsAndRejectsOldOrDifferentTargets() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await branch(f)
        let original = StoryTurn(id: UUID(), sequence: 1, action: "", narration: "A",
            envelope: .init(kind: .assistant, speaker: room.characterName, speakerID: room.speakerID,
                originalReply: Data(#"{"opaque":1,"extra":{"old":{"key":1,"password":"sample"}}}"#.utf8),
                originalSwipe: Data(#"{"other":2,"extra":{"old":{"key":1,"password":"sample"}}}"#.utf8)))
        func change(previous: String, extra: String) throws -> StoryPluginContinuation {
            let bytes = try StoryChatJSONL.bytes(["turn": original.id.uuidString, "swipe": 0,
                "previous": previous, "text": "B", "extra": extra])
            return try StoryPluginContinuation(session: room, last: original, proposed: String(decoding: bytes, as: UTF8.self))
        }
        let edited = try change(previous: "A", extra: #"{"old":{"key":1},"roll":7}"#)
        #expect(edited.review?.contains("sample") == false)
        let reply = try StoryChatJSONL.object(edited.projected.envelope?.originalReply)
        let swipe = try StoryChatJSONL.object(edited.projected.envelope?.originalSwipe)
        #expect(reply["opaque"] as? Int == 1 && swipe["other"] as? Int == 2)
        for row in [reply, swipe] {
            let fields = try #require(row["extra"] as? [String: Any])
            #expect(fields["roll"] as? Int == 7)
            let old = try #require(fields["old"] as? [String: Any])
            #expect(old["password"] as? String == "sample")
        }
        #expect(throws: StoryTurnError.staleCount) { try change(previous: "B", extra: "{}") }
        #expect(throws: StoryTurnError.invalidAction) { try change(previous: "A", extra: "{}") }
        #expect(throws: StoryTurnError.staleCount) { try edited.projecting([], in: room) }
    }
}
