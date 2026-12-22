import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernWorldbookAPITests {
    private typealias Bridge = StoryTavernWorldbookBridge
    private typealias Fields = [String: Any]

    private func webKitRoundTrip(_ fields: Fields) throws -> Fields {
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        let object = try JSONSerialization.jsonObject(with: bytes)
        return try #require(object as? Fields)
    }

    private func branch(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "Reader", characterName: "Speaker", isPureTavern: true)
        return try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Reader",
                                                     premise: "", profile: cast.applying(to: .init()), title: "Room")
    }

    private func review(_ row: StoryWorldBookRecord, in bridge: Bridge) throws -> Bridge.Deletion {
        let name = try #require(row.groupName)
        let fields = try #require(bridge.entries(name).first { $0["id"] as? String == row.id })
        let uid = try #require(fields["uid"] as? Int)
        let revision = try #require(fields["_yjRevision"] as? String)
        return try bridge.deletion(name: name, id: row.id, uid: uid, revision: revision)
    }

    @Test func bindingNarrowsTheWholeLocalBookAndKeepsPriorBooksForThisSpeakerOnly() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        var cast = StoryCast(playerName: "Reader", characterName: "Same")
        cast.add(.init(name: "Same"))
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "Reader",
                                                          premise: "", profile: cast.applying(to: .init()), title: "Local")
        let speaker = try #require(session.speakerID)
        let other = try #require(session.selectingGroupMember(cast.members[1].id))
        var previous = StoryWorldBookRecord(sessionID: session.id, content: "old", groupName: "A")
        var author = StoryWorldBook.Triggers()
        author.assignOwner(.speaker(speaker))
        let legacy = try JSONEncoder().encode(author)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("hostPrimaryBook"))
        let decoded = try JSONDecoder().decode(StoryWorldBook.Triggers.self, from: legacy)
        #expect(decoded.hostPrimaryBook == nil && decoded.speakerID == speaker)
        previous.triggers = author
        let left = StoryWorldBookRecord(sessionID: session.id, content: "left", groupName: "Z")
        let right = StoryWorldBookRecord(sessionID: session.id, content: "right", enabled: false, groupName: "Z")
        let shared = StoryWorldBookRecord(content: "global", groupName: "G")
        let initial = [previous, left, right, shared]
        for row in initial { try await fixture.store.saveStoryWorldBookEntry(row) }
        let bridge = Bridge(records: initial, sessionID: session.id)
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        var configuration = StoryTavernConfiguration()
        configuration.illustrationMode = .off
        let beforeTransfer = try await fixture.service.prepareStoryGeneration(
            session: session, expectedCount: 0, action: "step",
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: configuration
        )
        let approval = try StoryPluginWorldbookBinding(bridge: bridge, session: session, name: "Z", replacing: "A")
        #expect(approval.message.contains("left") && approval.message.contains("right") && approval.message.contains("A"))
        try await fixture.service.commitPluginWorldbookBinding(approval)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.service.runConfirmedStoryGeneration(beforeTransfer) { _, _ in
                Issue.record("Old world book access reached the synthetic transport")
                return "must not be saved"
            }
        }
        let saved = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        let book = saved.filter { $0.groupName == "Z" }
        #expect(Set(book.map(\.id)) == Set([left.id, right.id]) && saved.contains(shared) && saved.contains(previous))
        #expect(book.allSatisfy {
            $0.worldBookOwner == .speaker(speaker) && $0.triggers?.hostPrimaryBook == true &&
                $0.applies(to: session) && !$0.applies(to: other)
        })
        #expect(book.first(where: { $0.id == right.id })?.enabled == false)
        let rebound = Bridge(records: saved, sessionID: session.id)
        #expect(rebound.catalog(character: "Same")["character"] == ["Z", "A"])
        #expect(rebound.catalog(character: "Same")["chat"] == [])
        let portable = String(decoding: try StoryWorldBookJSON.encode(book, extras: true), as: UTF8.self)
        #expect(!portable.contains("hostPrimaryBook") && !portable.contains(speaker.uuidString))
        #expect(rebound.entries("Z").allSatisfy { $0["hostPrimaryBook"] == nil })
        let restore = try StoryPluginWorldbookBinding(bridge: rebound, session: session, name: "A", replacing: "Z")
        try await fixture.service.commitPluginWorldbookBinding(restore)
        let changed = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(Bridge(records: changed, sessionID: session.id).catalog(character: "Same")["character"] == ["A", "Z"])
        #expect(changed.filter { $0.groupName == "Z" }.allSatisfy {
            $0.triggers?.hostPrimaryBook == nil && $0.worldBookOwner == .speaker(speaker)
        })
    }

    @Test func primaryBindingRejectsUnapprovedScopeAndConcurrentMembershipChanges() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let first = StoryWorldBookRecord(sessionID: session.id, content: "first", groupName: "Local")
        let extra = StoryWorldBookRecord(sessionID: session.id, content: "later", groupName: "Local")
        let global = StoryWorldBookRecord(content: "shared", groupName: "Global")
        var persona = StoryWorldBookRecord(sessionID: session.id, content: "personal", groupName: "Persona")
        var settings = StoryWorldBook.Triggers()
        let player = try #require(session.profile?.cast?.personaID)
        settings.assignOwner(.persona(player))
        persona.triggers = settings
        let original = [first, global, persona]
        for row in original { try await fixture.store.saveStoryWorldBookEntry(row) }
        let bound = Bridge(records: original, sessionID: session.id, chatBinding: "Local", localBooks: ["Empty"])
        for name in ["Local", "Global", "Persona", "Empty", "Missing"] {
            #expect(throws: StoryTurnError.self) {
                try StoryPluginWorldbookBinding(bridge: bound, session: session, name: name, replacing: "")
            }
        }
        let bridge = Bridge(records: original, sessionID: session.id)
        #expect(throws: StoryTurnError.self) {
            try StoryPluginWorldbookBinding(bridge: bridge, session: session, name: "Local", replacing: "stale")
        }
        let approval = try StoryPluginWorldbookBinding(bridge: bridge, session: session, name: "Local", replacing: "")
        try await fixture.store.saveStoryWorldBookEntry(extra)
        await #expect(throws: StoryTurnError.self) { try await fixture.service.commitPluginWorldbookBinding(approval) }
        let unchanged = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(unchanged.contains(first) && unchanged.contains(extra) && unchanged.contains(global) && unchanged.contains(persona))
        try await fixture.store.deleteStoryWorldBookEntry(id: extra.id)
        var changed = first
        changed.content = "edited in workshop"
        try await fixture.store.saveStoryWorldBookEntry(changed)
        await #expect(throws: StoryTurnError.self) { try await fixture.service.commitPluginWorldbookBinding(approval) }
        let after = try await fixture.store.storyWorldBookEntries(sessionID: session.id)
        #expect(after.contains(changed))
    }

    @Test func emptyLocalBooksDoNotBindAutomaticallyOrClaimANameFromAnotherScope() throws {
        let id = UUID()
        let global = StoryWorldBookRecord(content: "global", groupName: "Fixed")
        let base = Bridge(records: [global], sessionID: id)
        let names = try base.creatingLocalBook("Notebook")
        let reserved = Bridge(records: [global], sessionID: id, localBooks: names)
        #expect(reserved.catalog(character: "Speaker")["names"] == ["Fixed", "Notebook"])
        #expect(reserved.catalog(character: "Speaker")["chat"] == [])
        #expect(reserved.canBindChatBook("Notebook"))
        #expect(throws: Bridge.Failure.self) { try reserved.creatingLocalBook("Fixed") }
        #expect(throws: Bridge.Failure.self) { try reserved.creatingLocalBook("Notebook") }
        let bound = Bridge(records: [global], sessionID: id, chatBinding: "Notebook", localBooks: names)
        #expect(bound.catalog(character: "Speaker")["chat"] == ["Notebook"])
        #expect(bound.entries("Notebook").isEmpty)
        let local = StoryWorldBookRecord(sessionID: id, content: "local", groupName: "Fixed")
        let mixed = Bridge(records: [global, local], sessionID: id)
        #expect(mixed.entries("Fixed").isEmpty && !mixed.canBindChatBook("Fixed") && mixed.hasNameConflict("Fixed"))
        #expect(mixed.catalog(character: "Speaker")["global"] == ["Fixed [全局]"])
        #expect(mixed.catalog(character: "Speaker")["chat"] == [])
        #expect(mixed.entries("Fixed [全局]").compactMap { $0["id"] as? String } == [global.id])
        #expect(mixed.entries("Fixed [本局]").compactMap { $0["id"] as? String } == [local.id])
        #expect(mixed.entries("Fixed [本局]").first?["readonly"] as? Bool == true)
        #expect(throws: Bridge.Failure.self) { try mixed.creatingLocalBook("Fixed") }
        #expect(throws: Bridge.Failure.self) { try mixed.changes([], name: "Fixed [本局]") }
        #expect(throws: Bridge.Failure.self) { try mixed.deletion(name: "Fixed", id: global.id, uid: 0, revision: "") }
        #expect(throws: Bridge.Failure.self) { try review(global, in: base) }
        #expect(throws: Bridge.Failure.self) {
            try mixed.changes([["id": local.id, "content": "other"]], name: "Fixed")
        }
    }

    @Test func deletionChecksBookUIDRevisionAndAllRetainedRows() throws {
        let id = UUID()
        let first = StoryWorldBookRecord(sessionID: id, content: "one", groupName: "Local")
        let second = StoryWorldBookRecord(sessionID: id, content: "two", groupName: "Local")
        let bridge = Bridge(records: [first, second], sessionID: id)
        let target = try review(first, in: bridge)
        let untouched = try bridge.changes([], name: "Local")
        #expect(untouched.rows.isEmpty && untouched.originals == [first, second])
        #expect(throws: Bridge.Failure.self) { try bridge.changes([], name: "Local", deleting: [target]) }
        #expect(throws: Bridge.Failure.self) { try bridge.changes([], name: "Other", deleting: [target]) }
        #expect(throws: Bridge.Failure.self) { try bridge.changes([], name: "Local", deleting: [target, target]) }
        #expect(throws: Bridge.Failure.self) {
            try bridge.deletion(name: "Local", id: second.id, uid: target.uid, revision: target.revision)
        }
        let remaining = bridge.entries("Local").filter { $0["id"] as? String == second.id }
        let stripped = remaining.map { $0.filter { $0.key != "_yjRevision" } }
        #expect(throws: Bridge.Failure.self) { try bridge.changes(stripped, name: "Local", deleting: [target]) }
        let changes = try bridge.changes(remaining, name: "Local", deleting: [target])
        #expect(changes.rows.isEmpty && changes.originals == [first, second])
        var modified = first
        modified.content = "changed"
        let later = Bridge(records: [modified, second], sessionID: id)
        #expect(throws: Bridge.Failure.self) { try later.changes(remaining, name: "Local", deleting: [target]) }
    }

    @Test func deletionAndSurvivingEditsCommitTogetherWithDatabaseVersionChecks() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let id = session.id
        let first = StoryWorldBookRecord(sessionID: id, content: "one", groupName: "Local")
        let second = StoryWorldBookRecord(sessionID: id, content: "two", groupName: "Local")
        let fixed = StoryWorldBookRecord(content: "outside", groupName: "Fixed")
        for row in [first, second, fixed] { try await fixture.store.saveStoryWorldBookEntry(row) }
        let bridge = Bridge(records: [first, second, fixed], sessionID: id)
        let target = try review(first, in: bridge)
        var edited = second
        edited.content = "changed"
        let collision = StoryWorldBookRecord(id: fixed.id, sessionID: id, content: "conflict")
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.saveTavernWorldBookChanges([edited, collision], originals: [first, second],
                sessionID: id, for: session, deleting: [target])
        }
        let rolledBack = try await fixture.store.storyWorldBookEntries(sessionID: id)
        #expect(rolledBack.contains(first) && rolledBack.contains(second) && rolledBack.contains(fixed))
        let lateGlobal = StoryWorldBookRecord(content: "new", groupName: "Local")
        try await fixture.store.saveStoryWorldBookEntry(lateGlobal)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.saveTavernWorldBookChanges([], originals: [first, second],
                sessionID: id, for: session, deleting: [target])
        }
        try await fixture.store.deleteStoryWorldBookEntry(id: lateGlobal.id)
        try await fixture.store.saveStoryWorldBookEntry(edited)
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.saveTavernWorldBookChanges([], originals: [first, second],
                sessionID: id, for: session, deleting: [target])
        }
        try await fixture.store.saveTavernWorldBookChanges([second], originals: [first, edited],
            sessionID: id, for: session, deleting: [target])
        let committed = try await fixture.store.storyWorldBookEntries(sessionID: id)
        #expect(!committed.contains(first) && committed.contains(second) && committed.contains(fixed))
        await #expect(throws: StoryTurnError.self) {
            try await fixture.store.saveTavernWorldBookChanges([], originals: [first, edited],
                sessionID: id, for: session, deleting: [target])
        }
    }

    @Test func trialScanRespectsNewestFirstMessagesBudgetAndVisibleGroups() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await branch(fixture)
        let id = session.id
        var trigger = StoryWorldBook.Triggers()
        trigger.messageDepth = true
        trigger.recursive = false
        trigger.includeNames = true
        var focus = StoryWorldBookRecord(sessionID: id, keywords: ["sun"], content: "match",
                                         scanDepth: 1, groupName: "Light")
        focus.triggers = trigger
        let other = StoryWorldBookRecord(sessionID: id, content: "other", constant: true, groupName: "Hidden")
        let guarded = StoryWorldBookRecord(sessionID: id, content: "never", constant: true,
                                           groupName: "Light", spoilerGuard: true)
        var falseSpeaker = StoryWorldBookRecord(sessionID: id, keywords: [session.characterName],
                                                 content: "not supplied", groupName: "Light")
        falseSpeaker.triggers = trigger
        let bridge = Bridge(records: [focus, other, guarded, falseSpeaker], sessionID: id)
        let found = try await bridge.preview(session: session, names: ["Light", "Light"], newestFirst: ["sun", "moon"],
                                             tokenBudget: 100, scan: [:])
        let rows = try #require(try JSONSerialization.jsonObject(with: found) as? [Fields])
        #expect(rows.count == 1 && rows.first?["id"] as? String == focus.id && rows.first?["world"] as? String == "Light")
        let older = try await bridge.preview(session: session, names: ["Light"], newestFirst: ["moon", "sun"],
                                             tokenBudget: 100, scan: [:])
        let blocked = try await bridge.preview(session: session, names: ["Light"], newestFirst: ["sun"],
                                               tokenBudget: 0, scan: [:])
        #expect(older == Data("[]".utf8) && blocked == older)
        await #expect(throws: Bridge.Failure.self) {
            try await bridge.preview(session: session, names: ["Missing"], newestFirst: [], tokenBudget: 100, scan: [:])
        }
        let unchanged = try await fixture.store.storyWorldBookEntries(sessionID: id)
        #expect(unchanged.isEmpty)
    }

    @Test func emptyBindingNeedsNoRowAndCannotClaimAnotherOwner() throws {
        let id = UUID()
        let global = StoryWorldBookRecord(content: "world", groupName: "Global")
        var speaker = StoryWorldBookRecord(sessionID: id, content: "actor", groupName: "Card")
        var owner = StoryWorldBook.Triggers()
        owner.assignOwner(.speaker(UUID()))
        speaker.triggers = owner
        let entries = [speaker, global]
        let bridge = Bridge(records: entries, sessionID: id)
        #expect(bridge.canBindChatBook("Local"))
        #expect(!bridge.canBindChatBook("Card") && !bridge.canBindChatBook("Global"))
        let bound = Bridge(records: entries, sessionID: id, chatBinding: "Local")
        #expect(bound.entries("Local").isEmpty && bound.catalog(character: "Current")["chat"] == ["Local"])
        #expect(bound.canBindChatBook("Local") && !bound.canBindChatBook("Another"))
        #expect(Bridge(records: entries, sessionID: id, chatBinding: "Card").chatBinding == nil)
    }

    @Test func emptyEntryThenFieldUpdatesKeepTheSameRealRowAndRejectStaleCreates() throws {
        let id = UUID()
        let fresh: Fields = ["uid": 0, "_yjNew": true, "content": "", "key": ["initial"], "position": 0, "depth": 6,
                             "disable": true, "sticky": NSNull(), "cooldown": NSNull(), "delay": NSNull()]
        let empty = Bridge(records: [], sessionID: id, chatBinding: "Book")
        let legacy = try webKitRoundTrip(["id": 0, "content": "legacy"])
        let unnumbered = try webKitRoundTrip(["content": "automatic"])
        let allocated = try empty.changes([legacy, unnumbered], name: "Book")
        #expect(allocated.rows.first { $0.content == "legacy" }?.triggers?.sourceEntryID == "0")
        #expect(allocated.rows.first { $0.content == "automatic" }?.triggers?.sourceEntryID == "1")
        #expect(throws: Bridge.Failure.self) {
            try empty.changes([["uid": NSNull(), "content": "invalid"]], name: "Book")
        }
        let created = try empty.changes([webKitRoundTrip(fresh)], name: "Book")
        let row = try #require(created.rows.first)
        #expect(row.sessionID == id.uuidString && UUID(uuidString: row.id) != nil && row.content.isEmpty)
        #expect(!row.enabled && row.triggers?.sourceEntryID == "0" && row.triggers?.injectionDepth == nil)
        let first = Bridge(records: [row], sessionID: id, chatBinding: "Book")
        #expect(throws: Bridge.Failure.self) { try first.changes([fresh], name: "Book") }
        var fields = try #require(first.entries("Book").first)
        #expect(fields["depth"] as? Int == 6 && fields["sticky"] is NSNull)
        fields["position"] = 4
        fields["content"] = "line one\nline two | /send"
        fields["keys"] = ["edited", "two"]
        fields["secondary_keys"] = ["secondary"]
        fields["exclude_recursion"] = true
        fields["preventRecursion"] = false
        fields["role"] = 1
        let result = try first.changes([webKitRoundTrip(fields)], name: "Book")
        let saved = try #require(result.rows.first)
        #expect(result.originals == [row] && saved.id == row.id && saved.keywords == ["edited", "two"])
        #expect(saved.triggers?.injectionDepth == 6 && saved.triggers?.injectionRole == "user")
        #expect(saved.triggers?.secondaryKeywords == ["secondary"] && saved.triggers?.excludeRecursion == true)
        #expect(saved.triggers?.messageDepth == true && saved.triggers?.preventRecursion == false)
        let latest = Bridge(records: [saved], sessionID: id)
        #expect(throws: Bridge.Failure.self) { try latest.changes([fields], name: "Book") }
        let view = try #require(latest.entries("Book").first)
        #expect(view["uid"] as? Int == 0 && view["key"] as? [String] == saved.keywords)
        #expect(view["content"] as? String == saved.content && view["cooldown"] is NSNull)
    }

    @Test func nativeFallbackUIDsSurviveUnrelatedInsertsAndStayJavaScriptSafe() throws {
        let id = UUID()
        let first = StoryWorldBookRecord(id: "z", sessionID: id, content: "last", groupName: "Set")
        let other = StoryWorldBookRecord(id: "a", sessionID: id, content: "first", groupName: "Set")
        let prior = Bridge(records: [first], sessionID: id)
        let later = Bridge(records: [other, first], sessionID: id)
        let value = try #require(prior.entries("Set").first?["uid"] as? Int)
        #expect(later.entries("Set").last?["uid"] as? Int == value)
        #expect(value >= 0 && value <= 9_007_199_254_740_991)
        let invalid: Fields = ["uid": 9_007_199_254_740_992, "content": "too large"]
        #expect(throws: Bridge.Failure.self) { try later.changes([invalid], name: "Set") }
    }

    @Test func legacyRecursionPreservesScanMeaningAndGlobalRowsStayUntouched() throws {
        let id = UUID()
        var global = StoryWorldBookRecord(content: "shared", groupName: "Book", spoilerGuard: true)
        var t = StoryWorldBook.Triggers()
        t.preventRecursion = true
        t.authorFields = Data(#"{"annotation":"private"}"#.utf8)
        global.triggers = t
        let bridge = Bridge(records: [global], sessionID: id)
        let raw = try #require(bridge.entries("Book").first)
        var fields = try webKitRoundTrip(raw)
        #expect(fields["extensions"] == nil && fields["annotation"] == nil && fields["readonly"] as? Bool == true)
        #expect(fields["excludeRecursion"] as? Bool == true && fields["preventRecursion"] as? Bool == false)
        let unchanged = try bridge.changes([fields], name: "Book")
        #expect(unchanged.rows.isEmpty && unchanged.originals.isEmpty)
        fields["preventRecursion"] = true
        #expect(throws: Bridge.Failure.self) { try bridge.changes([fields], name: "Book") }
    }

    @Test func webEditsRespectMixedActivationListsAndTheOriginalOwner() throws {
        let id = UUID()
        let row = StoryWorldBookRecord(sessionID: id, content: "signal", groupName: "Harbor")
        let bridge = Bridge(records: [row], sessionID: id)
        var fields = try #require(bridge.entries("Harbor").first)
        fields["key"] = ["Boat", NSNull()] as [Any]
        fields["keysecondary"] = [NSNull(), "Bell"] as [Any]
        fields["selective"] = true
        fields["triggers"] = ["normal", NSNull()] as [Any]
        fields["characterFilter"] = ["names": ["Anne", NSNull()] as [Any], "tags": [NSNull(), "River"] as [Any]]
        let changes = try bridge.changes([webKitRoundTrip(fields)], name: "Harbor")
        let updated = try #require(changes.rows.first)
        #expect(updated.id == row.id && updated.sessionID == id.uuidString && changes.originals == [row])
        let book = StoryWorldBook(entries: [updated.entry])
        var cast = StoryCast(playerName: "Lee", characterName: "Anne")
        cast.members[0].card.tags = ["River"]
        func hits(_ action: String, _ type: StoryGenerationType = .normal) -> [Int] {
            let room = StorySession(id: id, bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                                    roleName: "Lee", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                    profile: cast.applying(to: .init()))
            return book.references(turns: [], action: action, context: .init(session: room, generationType: type)).activationOrder
        }
        #expect(hits("Boat").isEmpty && hits("Boat Bell") == [0])
        #expect(hits("Boat Bell", .swipe).isEmpty)
        cast.members[0].card.tags = ["Hill"]
        #expect(hits("Boat Bell").isEmpty)
        let fresh = Bridge(records: [updated], sessionID: id)
        let echo = try #require(fresh.entries("Harbor").first)
        #expect(try fresh.changes([webKitRoundTrip(echo)], name: "Harbor").rows.isEmpty)
    }

    @Test func normalizedActivationPersistsNullableTimersAndClearsOnlyExplicitFilters() throws {
        let id = UUID()
        var row = StoryWorldBookRecord(sessionID: id, content: "note", groupName: "Chat")
        var t = StoryWorldBook.Triggers()
        t.messageDepth = true
        t.generationTypes = ["normal"]
        t.sticky = 2
        t.filterNames = ["speaker"]
        t.excludeFilter = true
        t.scoringGroups = ["A"]
        row.triggers = t
        let bridge = Bridge(records: [row], sessionID: id)
        var fields = try #require(bridge.entries("Chat").first)
        let normalized: Fields = [
            "triggers": [String](), "ignoreBudget": true, "useProbability": false, "group": "",
            "sticky": NSNull(), "cooldown": NSNull(), "delay": NSNull(), "characterFilter": NSNull()
        ]
        fields.merge(normalized) { _, replacement in replacement }
        let changes = try bridge.changes([webKitRoundTrip(fields)], name: "Chat")
        let updated = try #require(changes.rows.first)
        #expect(updated.triggers?.filterNames == nil && updated.triggers?.excludeFilter == nil)
        #expect(updated.triggers?.ignoreBudget == true && updated.triggers?.useProbability == false)
        #expect(updated.triggers?.generationTypes?.isEmpty == true && updated.triggers?.sticky == 0)
        let next = Bridge(records: [updated], sessionID: id)
        let read = try #require(next.entries("Chat").first)
        #expect(read["characterFilter"] == nil && read["group"] as? String == "")
        #expect(read["sticky"] is NSNull && read["cooldown"] is NSNull && read["delay"] is NSNull)
        let roundTrip = try next.changes([webKitRoundTrip(read)], name: "Chat")
        #expect(roundTrip.rows.isEmpty)
    }
}
