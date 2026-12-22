import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldBookOwnershipTests {
    private func session(_ cast: StoryCast, id: UUID = UUID()) -> StorySession {
        StorySession(id: id, bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                     roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(),
                     profile: cast.applying(to: .init()))
    }

    private func record(_ text: String, _ owner: StoryWorldBook.Owner, _ session: StorySession,
                        id: String = UUID().uuidString) -> StoryWorldBookRecord {
        var row = StoryWorldBookRecord(id: id, sessionID: owner.isGlobal ? nil : session.id,
                                       keywords: [text], content: text, constant: true)
        var triggers = StoryWorldBook.Triggers()
        triggers.label = text
        triggers.sourceCard = "Original name"
        triggers.assignOwner(owner)
        row.triggers = triggers
        return row
    }

    @Test func duplicateNamesUseMemberAndPersonaIDsAndExplicitSourceScopes() throws {
        var cast = StoryCast(playerName: "Player", characterName: "Same")
        cast.add(.init(name: "Same"))
        cast.personas.append(.init(name: "Player"))
        cast.members[0].card.sourceID = "first"
        cast.members[1].card.sourceID = "second"
        let original = session(cast)
        let member = record("member", .speaker(cast.members[0].id), original)
        let player = record("player", .persona(cast.personaID), original)
        let local = record("local", .card("first"), original)
        let shared = record("shared", .sharedCard("first"), original)
        let all = [member, player, local, shared]
        #expect(all.allSatisfy { $0.isIdentityBound && $0.applies(to: original) && $0.entry.applies(to: original) })
        #expect(all.filter { $0.applies(to: session(cast)) } == [shared])
        cast.personaID = cast.personas[1].id
        cast.members[0].card.name = "Renamed"
        let renamed = session(cast, id: original.id)
        #expect(all.filter { $0.applies(to: renamed) } == [member, local, shared])
        cast.speakerID = cast.members[1].id
        let second = session(cast, id: original.id)
        #expect(!all.contains { $0.applies(to: second) })
        cast.members[1].card.sourceID = "first"
        let clone = session(cast, id: original.id)
        #expect(all.filter { $0.applies(to: clone) } == [local, shared])
        cast.removeMember(id: cast.members[0].id)
        cast.add(.init(name: "Same"))
        #expect(!member.applies(to: session(cast, id: original.id)))
        let writingForPlayer = original.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(all.filter { $0.applies(to: writingForPlayer) } == [player])
        var legacy = original
        legacy.profile = .init(tavernCard: original.profile?.tavernCard)
        #expect(all.filter { $0.applies(to: legacy) } == [local, shared])
        let impersonate = StoryWorldBook.ScanContext(session: legacy, generationType: .impersonate)
        let trial = StoryWorldBook(entries: all.map(\.entry)).references(turns: [], action: "", context: impersonate)
        let allOutsideOwner = trial.evidence.allSatisfy(\.outsideOwner)
        #expect(allOutsideOwner)
    }

    // Choosing a different speaker changes the active filters, even while both members remain present.
    @Test func characterAndTagFiltersFollowOneSpeakerFromImportToRequest() throws {
        let raw = Data(#"""
        {"entries":{"note":"reserved",
          "a":{"displayIndex":2,"content":"tide-a","constant":true,"characterFilter":{"names":["舟"],"tags":["海","潮"]}},
          "b":{"displayIndex":1,"content":"tide-b","constant":true,"characterFilter":{"names":["岚"],"tags":["山"]}},
          "c":{"displayIndex":3,"content":"mixed","constant":true,"characterFilter":{"names":["岚"],"tags":["海"]}},
          "d":{"displayIndex":4,"content":"only-a","constant":true,"characterFilter":{"names":["舟"]}},
          "e":{"displayIndex":5,"content":"not-b","constant":true,"characterFilter":{"names":["岚"],"isExclude":true}},
          "f":{"displayIndex":6,"content":"excluded","constant":true,"characterFilter":{"names":["岚"],"tags":["海"],"isExclude":true}},
          "g":{"displayIndex":7,"content":"shared","constant":true},"reserved":null}}
        """#.utf8)
        let entries = try StoryTavernCardParser.parseStandaloneWorldBook(data: raw)
        #expect(entries.compactMap(\.triggers.sourceEntryID) == ["b", "a", "c", "d", "e", "f", "g"])
        var cast = StoryCast(playerName: "客", characterName: "舟")
        cast.members[0].card.tags = ["海"]
        cast.add(.init(name: "岚"))
        cast.members[1].card.tags = ["山"]
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid")), model: "test")
        var options = StoryTavernConfiguration()
        options.illustrationMode = .off
        options.worldBook = StoryWorldBook(entries: entries)
        func check(_ expected: Set<String>) throws {
            let room = session(cast)
            let hits = options.worldBook.references(turns: [], action: "问路", context: .init(session: room))
            #expect(Set(hits.activationOrder.map { entries[$0].content }) == expected)
            let draft = try StoryGenerationBuilder.prepare(session: room, turns: [], preset: nil, action: "问路",
                                                           configuration: config, tavern: options)
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let text = try JSONDecoder().decode(Wire.self, from: draft.body).messages.map(\.content).joined(separator: "\n")
            #expect(Set(entries.map(\.content).filter { text.contains($0) }) == expected)
        }
        try check(["tide-a", "only-a", "not-b", "shared"])
        cast.speakerID = cast.members[1].id
        try check(["tide-b", "shared"])
        cast.members[1].card.name = "舟"
        try check(["only-a", "not-b", "excluded", "shared"])
    }

    // A partially populated condition list must not turn a scoped book into a global match.
    @Test func mixedConditionSlotsKeepTheirMeaningThroughImportAndNextRequest() throws {
        let data = Data(#"""
        {"entries":[
          {"content":"wrong-person","constant":true,"characterFilter":{"names":[null,"Other"]}},
          {"content":"wrong-tag","constant":true,"characterFilter":{"tags":["Mountain",false]}},
          {"content":"retry-only","constant":true,"triggers":["swipe",null]},
          {"content":"excluded","constant":true,"characterFilter":{"names":[null,"River"],"isExclude":true}},
          {"content":"unmatched","constant":true,"characterFilter":{"names":[null]}},
          {"content":"speaker","constant":true,"characterFilter":{"tags":[null,"Lake"],"names":["River",null]}},
          {"content":"primary","key":["Boat",null]},
          {"content":"secondary","keys":["Boat"],"secondary_keys":[null,"Bell"],"selective":true},
          {"content":"all-keys","key":["Boat"],"keysecondary":["Bell",null],"selective":true,"selectiveLogic":3}]}
        """#.utf8)
        let entries = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
        var cast = StoryCast(playerName: "Guest", characterName: "River")
        cast.members[0].card.tags = ["Lake"]
        let room = session(cast)
        var options = StoryTavernConfiguration()
        options.illustrationMode = .off
        options.worldBook = StoryWorldBook(entries: entries)
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid")), model: "test")
        for action in ["Boat", "Boat Bell"] {
            let draft = try StoryGenerationBuilder.prepare(session: room, turns: [], preset: nil, action: action,
                                                           configuration: config, tavern: options)
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let text = try JSONDecoder().decode(Wire.self, from: draft.body).messages.map(\.content).joined(separator: "\n")
            let expected: Set<String> = action == "Boat" ? ["speaker", "primary"] : ["speaker", "primary", "secondary"]
            #expect(Set(entries.map(\.content).filter { text.contains($0) }) == expected)
        }
        let trial = options.worldBook.references(turns: [], action: "Boat", context: .init(session: room, generationType: .swipe))
        #expect(Set(trial.activationOrder.map { entries[$0].content }) == ["speaker", "primary", "retry-only"])
    }

    // Card-local rows with the same author ID and same name must not cross speakers or revive an opted-out book.
    @Test func alternateOpeningAndSameNamedEmbeddedBooksSurviveChangingSpeaker() throws {
        func card(_ book: String) throws -> StoryTavernCard {
            let raw = #"{"name":"舟","first_mes":" ","alternate_greetings":["{{user}}遇见{{char}}。"],"character_book":{"entries":[null,{"id":7,"keys":["遇见"],"content":"\#(book)"}]}}"#
            return try StoryTavernCardParser.parse(data: Data(raw.utf8))
        }
        let first = try card("first-only")
        var cast = StoryCast(playerName: "过客")
        cast.add(.init(card: first.fields))
        cast.add(.init(card: try card("second-only").fields))
        cast.add(.init(card: try card("omitted").fields, includeWorldBook: false))
        let opening = try #require(cast.greetings.first)
        cast.rememberOpeningIdentities()
        let entries = try cast.applying(to: .init()).initialCardEntries()
        #expect(entries.map(\.content) == ["first-only", "second-only"])
        let id = UUID()
        let records = entries.map { StoryWorldBookRecord(entry: $0, sessionID: id) }
        let saved = try JSONDecoder().decode([StoryWorldBookRecord].self, from: JSONEncoder().encode(records))
        let book = StoryWorldBook(entries: saved.map(\.entry))
        cast.discardCreationBooks()
        cast = try JSONDecoder().decode(StoryCast.self, from: JSONEncoder().encode(cast))
        for index in cast.members.indices {
            cast.speakerID = cast.members[index].id
            var room = session(cast, id: id)
            room.customOpening = opening.text
            #expect(room.displayOpening == "过客遇见舟。")
            let hits = book.references(turns: [], action: "等候", context: .init(session: room))
            #expect(hits.activationOrder == (index < 2 ? [index] : []))
            #expect(book.references(turns: [], action: "遇见", context: .init(session: session(cast))).activationOrder.isEmpty)
            #expect(try cast.applying(to: .init()).initialCardEntries().isEmpty)
        }
    }

    @Test func legacySourceLabelsDoNotBindAndConflictingOwnersFailClosed() throws {
        let cast = StoryCast(characterName: "Someone else")
        let current = session(cast)
        let local = record("legacy", .session, current)
        let global = record("global", .global, current)
        let data = try JSONEncoder().encode([local, global])
        let legacy = String(decoding: data, as: UTF8.self)
        #expect(!legacy.contains("speakerID") && !legacy.contains("personaID") && !legacy.contains("speakerCardID"))
        #expect(try JSONDecoder().decode([StoryWorldBookRecord].self, from: data) == [local, global])
        #expect(!local.isIdentityBound && local.applies(to: current) && !local.applies(to: session(cast)))
        #expect(!global.isIdentityBound && global.applies(to: session(cast)))
        var row = record("owned", .speaker(cast.members[0].id), current)
        let encoded = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(StoryWorldBookRecord.self, from: encoded) == row)
        row.triggers?.personaID = cast.personaID
        #expect(row.worldBookOwner == .invalid && !row.applies(to: current) && !row.entry.applies(to: current))
        var invalidGlobal = global
        invalidGlobal.triggers?.speakerID = cast.members[0].id
        #expect(invalidGlobal.worldBookOwner == .invalid && !invalidGlobal.applies(to: current))
        let untrusted = Data(#"{"entries":[{"content":"foreign","speakerCardID":"first","extensions":{"speakerID":"foreign"}}]}"#.utf8)
        let external = try StoryWorldBook.Entry.importSillyTavernJSON(untrusted, sessionID: current.id)
        #expect(external.map(\.worldBookOwner) == [.session])
    }

    @Test func excludedRowsCannotClaimBudgetGroupsTimersOutletsOrRecursion() {
        let cast = StoryCast(characterName: "Active")
        let current = session(cast)
        let other = StoryWorldBook.Owner.speaker(UUID())
        var competing = record("recursive-key", other, current)
        competing.priority = -1
        competing.triggers?.scoringGroup = "group"
        competing.triggers?.sticky = 9
        competing.triggers?.groupOverride = true
        var guarded = record("public", other, current)
        guarded.spoilerGuard = true
        var deep = record("hidden-depth", other, current)
        deep.triggers?.injectionDepth = 1
        var outlet = record("hidden-outlet", other, current)
        outlet.triggers?.outletName = "test"
        var active = record("public", .persona(cast.personaID), current)
        active.triggers?.scoringGroup = "group"
        active.triggers?.cooldown = 2
        let chained = StoryWorldBook.Entry("chained", keywords: ["recursive-key"])
        var book = StoryWorldBook(entries: [competing, guarded, deep, outlet, active].map(\.entry) + [chained])
        book.lastActivation[competing.id] = 0
        let hits = book.references(turns: [], action: "test", context: .init(session: current),
                                   tokenBudget: 1, captureOrigins: true, tokenCost: { _ in 1 })
        #expect(hits[.beforeHistory]?.map(\.content) == ["public"])
        #expect(hits.guarded.isEmpty && hits.atDepth.isEmpty && hits.outlets.isEmpty)
        #expect(hits.newActivations == Set([active.id]))
        #expect(hits.evidence.prefix(4).allSatisfy { $0.reason == .disabled && $0.outsideOwner && $0.origins.isEmpty })
        #expect(hits.evidence.last?.reason == .noMatch)
        #expect(book.references(turns: [], action: "test")[.beforeHistory] == nil)
    }

    @Test func scopeMoveUsesFreshIDRejectsStaleRowsAndPreservesOrderOnReopen() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(characterName: "Speaker")
        let current = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                     premise: "", profile: cast.applying(to: .init()))
        let other = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Other", premise: "")
        let global = record("original", .global, current)
        let neighbor = record("neighbor", .global, current)
        try await f.service.saveOwnedStoryWorldBookEntry(global, replacing: nil, in: nil)
        try await f.service.saveOwnedStoryWorldBookEntry(neighbor, replacing: nil, in: nil)
        let change = record("original", .speaker(cast.members[0].id), current, id: global.id)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.saveOwnedStoryWorldBookEntry(change, replacing: global, in: other.id)
        }
        let unknown = record("unknown", .persona(UUID()), current)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.saveOwnedStoryWorldBookEntry(unknown, replacing: nil, in: current.id)
        }
        try await f.service.saveOwnedStoryWorldBookEntry(change, replacing: global, in: current.id)
        let localRows = try await f.store.storyWorldBookEntries(sessionID: current.id)
        let local = try #require(localRows.first)
        #expect(local.id != global.id && localRows.map(\.content) == ["original", "neighbor"])
        #expect(local.worldBookOwner == change.worldBookOwner && local.triggers?.sourceCard == "Original name")
        #expect(try await f.store.storyWorldBookEntries(sessionID: other.id) == [neighbor])
        await #expect(throws: StoryTurnError.self) {
            try await f.service.saveOwnedStoryWorldBookEntry(global, replacing: global, in: nil)
        }
        let rebound = record("changed", .persona(cast.personaID), current, id: local.id)
        try await f.service.saveOwnedStoryWorldBookEntry(rebound, replacing: local, in: current.id)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.saveOwnedStoryWorldBookEntry(local, replacing: local, in: current.id)
        }
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.applicableStoryWorldBookEntries(sessionID: current.id) == [rebound, neighbor])
        let broadcast = record("changed", .global, current, id: rebound.id)
        try await reopened.saveOwnedStoryWorldBookEntry(broadcast, replacing: rebound, in: current.id)
        let shared = try await reopened.storyWorldBookEntries()
        #expect(shared.map(\.content) == ["changed", "neighbor"] && shared.first?.id != rebound.id)
        #expect(try await reopened.storyWorldBookEntries(sessionID: current.id) == shared)
    }

    @Test func joinImportsOnlyOptedInNewCopiesOnceAndNeverResurrectsDeletes() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let bytes = Data(#"""
        {"spec":"chara_card_v2","spec_version":"2.0","data":{"name":"Kai","character_book":{"name":"Book",
        "entries":[{"keys":["token"],"content":"lore","constant":true}]}}}
        """#.utf8)
        let card = try StoryTavernCardParser.parse(data: bytes)
        var cast = StoryCast()
        cast.add(.init(card: card.fields))
        let original = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                      premise: "", profile: cast.applying(to: .init()))
        let first = try await f.service.applicableStoryWorldBookEntries(sessionID: original.id)
        #expect(first.map(\.worldBookOwner) == [.speaker(cast.members[0].id)])
        var roster = StoryCast(session: original)
        var added = StoryCastMember(card: card.fields)
        added.importBookOnJoin = true
        roster.add(added)
        roster.add(.init(card: card.fields))
        roster.speakerID = added.id
        let joined = try await f.service.updateStoryCast(roster, expected: original)
        #expect(joined.profile?.cast?.members.allSatisfy { !$0.card.hasEmbeddedBook && $0.importBookOnJoin == nil } == true)
        let both = try await f.store.storyWorldBookEntries(sessionID: original.id)
        #expect(both.count == 2 && both.allSatisfy { $0.triggers?.sourceCard == "Kai" })
        let visible = try await f.service.applicableStoryWorldBookEntries(sessionID: original.id)
        #expect(visible.map(\.worldBookOwner) == [.speaker(added.id)])
        let fresh = try #require(visible.first)
        try await f.service.deleteStoryWorldBookEntry(id: fresh.id)
        _ = try await f.service.updateStoryCast(roster, expected: joined)
        #expect(try await f.store.storyWorldBookEntries(sessionID: original.id) == first)
        #expect(try await f.service.applicableStoryWorldBookEntries(sessionID: original.id).isEmpty)
    }

    @Test func previewSelectedSpeakerMatchesPreparedPluginToolAndPresetInputs() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "Player", characterName: "Kai")
        cast.add(.init(name: "Lin"))
        cast.speakerMode = .natural
        let current = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                     premise: "", profile: cast.applying(to: .init()))
        let hidden = record("excluded-fact", .speaker(cast.members[0].id), current)
        let visible = record("routed-fact", .speaker(cast.members[1].id), current)
        let player = record("persona-fact", .persona(cast.personaID), current)
        let all = [hidden, visible, player]
        for row in all {
            try await f.service.saveOwnedStoryWorldBookEntry(row, replacing: nil, in: current.id)
        }
        let action = "@Lin speak"
        let projected = current.selectingSpeaker(for: action, turns: [])
        #expect(projected.speakerID == cast.members[1].id)
        let preview = try await f.service.previewStoryWorldBook(sessionID: current.id, action: action,
                                                                generationType: .normal, tokenBudget: nil)
        #expect(preview.filter(\.outsideOwner).compactMap(\.recordID) == [hidden.id])
        #expect(preview.filter { $0.reason == .accepted }.compactMap(\.recordID) == [visible.id, player.id])
        var config = StoryTavernConfiguration()
        config.illustrationMode = .off
        let model = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let draft = try await f.service.prepareStoryGeneration(session: projected, expectedCount: 0, action: action,
                                                                configuration: model, tavern: config)
        let prompt = draft.messages.map(\.content).joined(separator: "\n")
        #expect(prompt.contains(visible.content) && prompt.contains(player.content) && !prompt.contains(hidden.content))
        #expect(draft.worldBookNames == [visible.content, player.content])
        #expect(draft.pluginAttempt.context.worldBookEntries.map(\.content) == [visible.content, player.content])
        #expect(Set(draft.initialToolState.originals.keys) == Set([visible.id, player.id]))
        let task = StoryPresetScheduledTask(id: "task", name: "task", commands: "", interval: 1, floorType: "all",
                                            triggerTiming: "any_message", disabled: false, buttonActivated: false,
                                            autoEnabled: false, extractRegex: "",
                                            scaffold: [.init(role: "system", text: "{$worldInfo}")], includeWorldInfo: true)
        let messages = StoryPresetTaskRunner.buildMessages(for: task, session: projected, profile: cast.applying(to: .init()),
                                                           turns: [], worldBookEntries: all, variables: [:])
        #expect(messages.map(\.content) == [visible.content + "\n" + player.content])
        let impersonation = try await f.service.previewStoryWorldBook(sessionID: current.id, action: "",
                                                                      generationType: .impersonate, tokenBudget: nil)
        #expect(impersonation.filter { $0.reason == .accepted }.compactMap(\.recordID) == [player.id])
        #expect(try await f.service.applicableStoryWorldBookEntries(sessionID: current.id) == [hidden, player])
        #expect(try await f.store.storyTurns(sessionID: current.id).isEmpty)
    }

    @Test func forkCopiesOwnerToChildOnlyAndLaterSwitchCannotChangeParent() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "Player", characterName: "Same")
        cast.add(.init(name: "Same"))
        let parent = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                   premise: "", profile: cast.applying(to: .init()))
        let local = record("fact", .speaker(cast.members[0].id), parent)
        try await f.service.saveOwnedStoryWorldBookEntry(local, replacing: nil, in: parent.id)
        _ = try await f.store.playStoryTurn(sessionID: parent.id, expectedCount: 0, action: "step")
        let child = try await f.service.forkStory(sessionID: parent.id, after: 1, expectedCount: 1)
        let copied = try await f.store.storyWorldBookEntries(sessionID: child.id)
        let only = try #require(copied.first)
        #expect(copied.count == 1 && only.id != local.id && only.worldBookOwner == local.worldBookOwner)
        #expect(only.applies(to: child) && !only.applies(to: parent) && !local.applies(to: child))
        var childCast = StoryCast(session: child)
        childCast.speakerID = cast.members[1].id
        _ = try await f.service.updateStoryCast(childCast, expected: child)
        #expect(try await f.service.applicableStoryWorldBookEntries(sessionID: child.id).isEmpty)
        #expect(try await f.service.applicableStoryWorldBookEntries(sessionID: parent.id) == [local])
    }

    @MainActor
    @Test func rewindAndForkPreserveReassignmentAndKeepTheNewOwnersBodyPrivate() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "访客", characterName: "同名")
        cast.add(.init(name: "同名"))
        let parent = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客",
                                                   premise: "", profile: cast.applying(to: .init()))
        let original = record("old", .speaker(cast.members[0].id), parent)
        try await f.service.saveOwnedStoryWorldBookEntry(original, replacing: nil, in: parent.id)
        let turn = try await f.store.playStoryTurn(sessionID: parent.id, expectedCount: 0, action: "step")
        let moved = record("new", .speaker(cast.members[1].id), parent, id: original.id)
        try await f.service.saveOwnedStoryWorldBookEntry(moved, replacing: original, in: parent.id)
        let first = try await f.store.storyTavernHookWorkspace(for: parent, requestID: UUID(), turns: [], rewindingLast: turn.id)
        #expect(first.entries.isEmpty)
        first.cancel()
        let other = try #require(parent.selectingGroupMember(cast.members[1].id))
        let second = try await f.store.storyTavernHookWorkspace(for: other, requestID: UUID(), turns: [], rewindingLast: turn.id)
        #expect(second.entries.map(\.content) == ["new"])
        second.cancel()
        let child = try await f.service.forkStory(sessionID: parent.id, after: 0, expectedCount: 1)
        let copied = try await f.store.storyWorldBookEntries(sessionID: child.id)
        #expect(copied.map(\.content) == ["new"])
        #expect(copied.first?.worldBookOwner == .speaker(cast.members[1].id))
        let forFirst = try await f.service.applicableStoryWorldBookEntries(sessionID: child.id)
        #expect(forFirst.isEmpty)
    }

    @Test func batchWorldBookToggleAndDeletionStayScopedAndPreserveMetadata() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let branchA = try await f.service.startStory(book: nil, roleKind: .original, roleName: "甲", premise: "")
        let branchB = try await f.service.startStory(book: nil, roleKind: .original, roleName: "乙", premise: "")
        var batchIDs: [String] = []
        for idx in 0..<405 {
            var entry = StoryWorldBookRecord(sessionID: branchA.id, keywords: ["k\(idx)"], content: "条目\(idx)",
                                             enabled: true, groupName: "大书")
            var triggers = StoryWorldBook.Triggers()
            triggers.label = "标签\(idx)"
            triggers.sourceBook = "大书"
            entry.triggers = triggers
            try await f.service.saveStoryWorldBookEntry(entry)
            batchIDs.append(entry.id)
        }
        let survivorA = StoryWorldBookRecord(sessionID: branchA.id, keywords: ["keepA"], content: "保留甲", enabled: true, groupName: "另册")
        let survivorB = StoryWorldBookRecord(sessionID: branchB.id, keywords: ["keepB"], content: "保留乙", enabled: true, groupName: "大书")
        try await f.service.saveStoryWorldBookEntry(survivorA)
        try await f.service.saveStoryWorldBookEntry(survivorB)

        #expect(try await f.service.setStoryWorldBookEntriesEnabled(ids: [], enabled: false) == 0)
        let disabled = try await f.service.setStoryWorldBookEntriesEnabled(ids: batchIDs + [batchIDs[0], ""], enabled: false)
        #expect(disabled == 405)
        let afterToggle = try await f.service.storyWorldBookEntries(sessionID: branchA.id)
        #expect(afterToggle.filter { batchIDs.contains($0.id) }.allSatisfy { !$0.enabled && $0.groupName == "大书" && $0.triggers?.sourceBook == "大书" })
        #expect(afterToggle.first { $0.id == survivorA.id }?.enabled == true)

        #expect(try await f.service.deleteStoryWorldBookEntries(ids: []) == 0)
        let deleted = try await f.service.deleteStoryWorldBookEntries(ids: batchIDs + [batchIDs[0], "missing"])
        #expect(deleted == 405)
        let remainingA = try await f.service.storyWorldBookEntries(sessionID: branchA.id)
        let remainingB = try await f.service.storyWorldBookEntries(sessionID: branchB.id)
        #expect(remainingA.map(\.id) == [survivorA.id])
        #expect(remainingB.map(\.id) == [survivorB.id])
    }

    @Test func batchWorldBookScopeMoveTransfersOrdinaryEntriesAndProtectsIdentityBoundRows() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(characterName: "灵儿")
        let branchA = try await f.service.startStory(book: nil, roleKind: .original, roleName: "甲",
                                                     premise: "", profile: cast.applying(to: .init()))
        let branchB = try await f.service.startStory(book: nil, roleKind: .original, roleName: "乙", premise: "")
        var localEntry = StoryWorldBookRecord(sessionID: branchA.id, keywords: ["山门"], content: "山门规矩",
                                              enabled: true, groupName: "宗门册")
        var triggers = StoryWorldBook.Triggers()
        triggers.label = "山门"
        localEntry.triggers = triggers
        let globalEntry = StoryWorldBookRecord(sessionID: nil, keywords: ["通宝"], content: "灵石汇率",
                                               enabled: false, groupName: "天下通志")
        let privateSpeaker = record("私密档案", .speaker(cast.members[0].id), branchA)
        try await f.service.saveStoryWorldBookEntry(localEntry)
        try await f.service.saveStoryWorldBookEntry(globalEntry)
        try await f.service.saveOwnedStoryWorldBookEntry(privateSpeaker, replacing: nil, in: branchA.id)

        // Moving to global transfers ordinary branch entry with a fresh ID while leaving speaker-bound private entry untouched.
        let movedToGlobal = try await f.service.moveStoryWorldBookEntriesScope(
            ids: [localEntry.id, privateSpeaker.id, globalEntry.id],
            sessionID: nil
        )
        #expect(movedToGlobal == 1)
        let globalsAfter = try await f.service.storyWorldBookEntries()
        let movedLocal = try #require(globalsAfter.first { $0.content == "山门规矩" })
        #expect(movedLocal.id != localEntry.id && movedLocal.sessionID == nil && movedLocal.groupName == "宗门册" && movedLocal.triggers?.label == "山门")
        #expect(!globalsAfter.contains { $0.id == localEntry.id })
        #expect(!globalsAfter.contains { $0.id == privateSpeaker.id })

        // Moving global entry into branchB assigns a fresh ID, keeps it out of branchA, and preserves enabled=false & groupName.
        let movedToB = try await f.service.moveStoryWorldBookEntriesScope(ids: [globalEntry.id], sessionID: branchB.id)
        #expect(movedToB == 1)
        let branchBRows = try await f.service.storyWorldBookEntries(sessionID: branchB.id)
        let movedGlobal = try #require(branchBRows.first { $0.content == "灵石汇率" })
        #expect(movedGlobal.id != globalEntry.id && movedGlobal.sessionID == branchB.id.uuidString && !movedGlobal.enabled && movedGlobal.groupName == "天下通志")
        let branchARows = try await f.service.storyWorldBookEntries(sessionID: branchA.id)
        #expect(!branchARows.contains { $0.content == "灵石汇率" })
        #expect(branchARows.contains { $0.id == privateSpeaker.id && $0.worldBookOwner == .speaker(cast.members[0].id) })
    }
}
