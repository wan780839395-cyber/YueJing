import Foundation
import Testing
@testable import ReaderDomain

struct StoryQuickReplyGenerationTests {
    private func config() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline")
    }

    private func scene(_ f: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "小满", characterName: "学徒")
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "小满", premise: "",
                                             profile: cast.applying(to: .init()), title: "小铺")
    }

    private func actions() throws -> [StoryQuickAction] {
        let bytes = Data(#"""
        [{"name":"门","qrList":[
            {"label":"敲门","executeBeforeGeneration":true,"message":"/setvar key=arrival 1 | /setinput {{input}} 木门"},
            {"label":"通知","automationId":"visit","message":"/run person={{user}} 店.招待 | /setvar key=name {{pipe}}"}]},
         {"name":"店","qrList":[
            {"label":"招待","isHidden":true,"message":"/qr-arg person 客人 | /incvar visits | /return {{arg::person}}"},
            {"label":"其他","automationId":"other","message":"/setvar key=other 1"}]}]
        """#.utf8)
        return try StoryQuickAction.importSillyTavernQuickRepliesJSON(bytes)
    }

    private func book(_ f: EPUBLibraryFixture, session: StorySession) async throws {
        let input = Data(#"""
        {"entries":[{"uid":1,"key":["木门"],"content":"门楣","automationId":"visit"},
                    {"uid":2,"key":["木门"],"content":"门铃","extensions":{"automation_id":"visit"}},
                    {"uid":3,"key":["木门"],"content":"关闭","disable":true,"automationId":"other"}]}
        """#.utf8)
        let book = try StoryWorldBookEntry.importSillyTavernJSON(input, sessionID: session.id)
        #expect(book.map { $0.triggers.automationID } == ["visit", "visit", "other"])
        let rows = book.map { StoryWorldBookRecord(entry: $0, sessionID: session.id) }
        let json = try StoryWorldBookJSON.encode(rows, extras: false)
        let reloaded = try StoryWorldBookEntry.importSillyTavernJSON(json)
        #expect(reloaded.compactMap(\.triggers.automationID).sorted() == ["other", "visit", "visit"])
        for row in rows { try await f.store.saveStoryWorldBookEntry(row) }
    }

    @MainActor
    @Test func preGenerationAndWorldInfoProposeInOrderAndCommitOnce() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        try await book(f, session: room)
        var library = try actions()
        let includesGeneration = library.contains(where: \.participatesInGeneration)
        #expect(!includesGeneration)
        for index in library.indices { library[index].offersEventPreviews = true }
        var options = StoryTavernConfiguration()
        let frame = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil,
            action: "轻敲", quickReplies: library, browserEvents: false)
        options.webHookRequestID = frame.requestID
        options.hookWorkspace = frame
        #expect(frame.pendingUser?.action == "轻敲 木门" && frame.variables == ["arrival":"1"])
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "轻敲",
                                                               configuration: config(), tavern: options)
        #expect(!draft.projectedPlayerMessage && draft.currentPlayerInput == "轻敲 木门")
        #expect(draft.quickReplyEffects.map(\.title) == ["敲门", "通知"])
        #expect(draft.quickReplyEffects.last?.plan.calls?.first?.id == library[2].id)
        #expect(draft.requiresQuickReplyReview && !draft.matchesQuickReplies([]))
        let staged = ["arrival":"1","name":"小满","visits":"1"]
        #expect(frame.variables == staged)
        #expect(draft.initialToolState.variables["name"] == "小满")
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values.isEmpty)
        let saved = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "门开了" }
        #expect(saved.action == "轻敲 木门")
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == staged)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "重复" }
        }
    }

    @MainActor
    @Test func cancellationAndFailureDiscardAllAutomaticMutations() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        try await book(f, session: room)
        var library = try actions()
        for index in library.indices { library[index].offersEventPreviews = true }
        for cancel in [true, false] {
            let frame = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil,
                action: "轻敲", quickReplies: library, browserEvents: false)
            var options = StoryTavernConfiguration()
            options.webHookRequestID = frame.requestID
            options.hookWorkspace = frame
            let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "轻敲",
                                                                   configuration: config(), tavern: options)
            #expect(frame.variables["visits"] == "1")
            if cancel {
                frame.cancel()
                await #expect(throws: CancellationError.self) {
                    try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "未发送" }
                }
            } else {
                await #expect(throws: StoryGenerationError.self) {
                    try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "" }
                }
            }
            #expect(try await f.store.exportStoryVariables(sessionID: room.id).values.isEmpty)
            #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
        }
    }

    @Test func localPermissionCannotImplicitlyAuthorizeAnotherSet() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let bytes = Data(#"""
        [{"name":"A","qrList":[{"label":"敲门","executeOnAi":true,"message":"/run B.记账"}]},
         {"name":"B","qrList":[{"label":"记账","isHidden":true,"message":"/incvar visits"}]}]
        """#.utf8)
        var library = try StoryQuickAction.importSillyTavernQuickRepliesJSON(bytes)
        library[0].offersEventPreviews = true
        library[0].autoApplyLocalVariables = true
        let first = try await f.service.previewQuickReply(library[0], session: room, turns: [], input: "",
                                                          event: .assistant, library: library)
        #expect(first.plan.calls?.first?.id == library[1].id && !first.permitsAutomaticLocalWrite)
        library[1].autoApplyLocalVariables = true
        let accepted = try await f.service.previewQuickReply(library[0], session: room, turns: [], input: "",
                                                             event: .assistant, library: library)
        #expect(accepted.permitsAutomaticLocalWrite)
        _ = try await f.service.applyQuickReply(accepted)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == ["visits":"1"])
    }

    @Test func worldInfoCannotChangeTheFrozenInputOrForceAnotherRequest() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        try await book(f, session: room)
        let bytes = Data(#"""
        {"qrList":[{"label":"改写","automationId":"visit","message":"/setvar key=bad 1 | /setinput 后门"},
                   {"label":"重复","automationId":"visit","message":"/setvar key=bad 2 | /send 还有 | /trigger"},
                   {"label":"计数","automationId":"visit","message":"/incvar visits"}]}
        """#.utf8)
        var library = try StoryQuickAction.importSillyTavernQuickRepliesJSON(bytes)
        for index in library.indices { library[index].offersEventPreviews = true }
        let id = UUID()
        let frame = try await f.store.storyTavernHookWorkspace(for: room, requestID: id, turns: [], rewindingLast: nil,
            action: "木门", quickReplies: library, browserEvents: false)
        var options = StoryTavernConfiguration()
        options.webHookRequestID = id
        options.hookWorkspace = frame
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "木门",
                                                                configuration: config(), tavern: options)
        #expect(draft.quickReplyEffects.filter { $0.skipped != nil }.count == 2)
        #expect(draft.currentPlayerInput == "木门")
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "行" }
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == ["visits":"1"])
        #expect(try await f.store.storyTurns(sessionID: room.id).count == 1)
    }

    @Test func rehearsalSharesTheInputAndActivationPlanButLeavesTheChatUntouched() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        try await book(f, session: room)
        var library = try actions()
        for index in library.indices { library[index].offersEventPreviews = true }
        let original = try await f.service.storyWorldBookTrial(sessionID: room.id, action: "轻敲", generationType: .normal,
                                                                tokenBudget: nil)
        #expect(original.scannedInput == "轻敲" && original.quickReplyEffects.isEmpty)
        #expect(!original.evidence.contains { $0.reason == .accepted })
        let trial = try await f.service.storyWorldBookTrial(sessionID: room.id, action: "轻敲", generationType: .normal,
            tokenBudget: nil, quickReplies: library)
        #expect(trial.scannedInput == "轻敲 木门")
        #expect(trial.quickReplyEffects.map(\.title) == ["敲门", "通知"])
        #expect(trial.quickReplyEffects.last?.plan.updates["visits"] == "1")
        #expect(trial.evidence.filter { $0.reason == .accepted }.count == 2)
        for mode in [StoryGenerationType.quiet, .impersonate] {
            let other = try await f.service.storyWorldBookTrial(sessionID: room.id, action: "轻敲", generationType: mode,
                tokenBudget: nil, quickReplies: library)
            #expect(other.quickReplyEffects.isEmpty && other.scannedInput == "轻敲")
        }
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values.isEmpty)
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
    }

    @MainActor
    @Test func oneWorkspaceCannotApplyAnActivationTwiceEvenBeforeApproval() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        try await book(f, session: room)
        var library = try actions()
        for index in library.indices { library[index].offersEventPreviews = true }
        let frame = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
            rewindingLast: nil, action: "轻敲", quickReplies: library, browserEvents: false)
        frame.lockPlayerText()
        var options = StoryTavernConfiguration()
        options.webHookRequestID = frame.requestID
        options.hookWorkspace = frame
        let first = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "轻敲",
                                                                configuration: config(), tavern: options)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "轻敲",
                                                        configuration: config(), tavern: options)
        }
        #expect(frame.variables["visits"] == "1")
        _ = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "门开了" }
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values["visits"] == "1")
    }
}
