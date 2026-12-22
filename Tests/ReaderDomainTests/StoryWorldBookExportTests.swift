import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldBookExportTests {
    typealias Object = [String: Any]
    typealias Source = StoryWorldBookExportSource
    typealias Owner = StoryWorldBook.Owner

    private func inspect(_ data: Data) throws -> [String: Object] {
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        return try #require(root["entries"] as? [String: Object])
    }

    private func session(_ cast: StoryCast, id: UUID = UUID()) -> StorySession {
        .init(id: id, bookID: "", versionID: "", bookTitle: "", roleKind: .original, roleName: "Player",
              premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
    }

    private func row(_ content: String, _ owner: Owner, _ session: StorySession, group: String? = nil) -> StoryWorldBookRecord {
        var result = StoryWorldBookRecord(sessionID: owner.isGlobal ? nil : session.id, content: content, groupName: group)
        var trigger = StoryWorldBook.Triggers()
        trigger.assignOwner(owner)
        trigger.sourceCard = "HIDDEN_SOURCE_NAME"
        result.triggers = trigger
        return result
    }

    @Test func exportedWorldInfoUsesEditedFieldsAndSurvivesTheStandalonePicker() throws {
        let original = Data(#"""
        {"name":"旧册","token_budget":413,"entries":{"37":{"uid":37,"key":["/灯{1,3}/i","灯,火"],"keysecondary":["潮","落"],
        "comment":"岸","content":"旧文","selective":true,"selectiveLogic":2,"constant":false,"order":9,
        "position":4,"depth":5,"role":2,"scanDepth":8,"disable":false,"caseSensitive":true,"matchWholeWords":false,
        "includeNames":false,"useProbability":true,"probability":29,"sticky":3,"cooldown":8,"delay":2,
        "delayUntilRecursion":3,"preventRecursion":true,"excludeRecursion":false,"recursive":true,
        "triggers":["normal","continue"],"group":"甲, 乙","groupWeight":17,"groupOverride":true,
        "ignoreBudget":true,"useGroupScoring":true,"characterFilter":{"names":["客"],"tags":["雨"],"isExclude":true},
        "matchCharacterDescription":true,"matchCharacterPersonality":true,"matchPersonaDescription":true,
        "matchCharacterDepthPrompt":true,"matchCreatorNotes":true,"matchScenario":true}}}
        """#.utf8)
        let parsed = try #require(try StoryTavernCardParser.parseStandaloneWorldBook(data: original).first)
        var item = StoryWorldBookRecord(entry: parsed, sessionID: nil)
        item.content = "  改后正文\n"
        item.enabled = false
        item.triggers?.probability = 77
        item.groupName = "新版"
        let data = try StoryWorldBookJSON.encode([item], extras: false)
        let object = try #require(try inspect(data)["37"])
        #expect(object["disable"] as? Bool == true && object["role"] as? Int == 2)
        #expect(object["key"] as? [String] == ["/灯{1,3}/i", "灯,火"])
        #expect(object["position"] as? Int == 4 && object["delayUntilRecursion"] as? Int == 3)
        let restored = try #require(try StoryTavernCardParser.parseStandaloneWorldBook(data: data).first)
        #expect(restored.content.utf8.elementsEqual(item.content.utf8))
        #expect(!restored.enabled && !restored.constant && restored.order == 9 && restored.groupName == "新版")
        #expect(restored.selective && restored.selectiveLogic == 2 && restored.secondaryKeywords == ["潮","落"])
        #expect(restored.probability == 77 && restored.scanDepth == 8 && restored.name == "岸")
        let t = restored.triggers
        #expect(t.injectionDepth == 5 && t.injectionRole == "assistant" && t.messageDepth == true)
        #expect(t.caseSensitive == true && t.matchWholeWords == false && t.includeNames == false)
        #expect(t.sticky == 3 && t.cooldown == 8 && t.delay == 2 && t.useProbability == true)
        #expect(t.delayUntilRecursion == true && t.recursionLevel == 3 && t.recursive == true)
        #expect(t.preventRecursion && t.excludeRecursion == false && t.generationTypes == ["normal","continue"])
        #expect(t.effectiveScoringGroups == ["甲","乙"] && t.groupOverride == true && t.groupWeight == 17)
        #expect(t.useGroupScoring == true && t.ignoreBudget == true && t.bookTokenBudget == 413)
        #expect(t.filterNames == ["客"] && t.filterTags == ["雨"] && t.excludeFilter == true)
        #expect(t.matchDescription == true && t.matchPersonality == true && t.matchPersona == true)
        #expect(t.matchNote == true && t.matchCreatorNotes == true && t.matchScenario == true)
    }

    @Test func allPositionsRoundTripAndImportedDisplayOrderSurvivesDuplicateIDs() throws {
        let input = (0..<14).map { n -> Object in
            ["uid": n == 6 ? 0 : n, "position": n % 8, "outletName": "echo", "content": "row-\(n)"]
        }
        let data = try JSONSerialization.data(withJSONObject: ["entries": input])
        let original = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
        let records = original.map { StoryWorldBookRecord(entry: $0, sessionID: nil) }
        let encoded = try StoryWorldBookJSON.encode(records, extras: false)
        let map = try inspect(encoded)
        #expect(map.count == 14)
        for (key, fields) in map {
            let index = try #require(fields["displayIndex"] as? Int)
            #expect(fields["uid"] as? Int == Int(key))
            #expect(fields["position"] as? Int == index % 8)
        }
        let reloaded = try StoryTavernCardParser.parseStandaloneWorldBook(data: encoded)
        #expect(reloaded.map(\.content) == original.map(\.content))
        #expect(reloaded.allSatisfy { $0.hasPortableGroup && $0.groupName == nil })
        #expect(reloaded[7].triggers.outletName == "echo")
        var moved = records[5]
        moved.position = .afterPreset
        let output = try StoryWorldBookJSON.encode([moved], extras: false)
        let changed = try #require(try inspect(output)["5"])
        #expect(changed["position"] as? Int == 1)
    }

    @Test func legacyNativeTimersAndGuardReturnWithoutSerializingPrivateRecordState() throws {
        let legacy = Data(#"""
        {"secondaryKeywords":[],"selective":false,"selectiveLogic":0,"probability":91,"preventRecursion":true,"sticky":3,"cooldown":0,"delay":2}
        """#.utf8)
        var item = StoryWorldBookRecord(content: "正文", constant: true, scanDepth: 9, spoilerGuard: true)
        item.triggers = try JSONDecoder().decode(StoryWorldBook.Triggers.self, from: legacy)
        let data = try StoryWorldBookJSON.encode([item], extras: true)
        let object = try #require(try inspect(data)["0"])
        #expect(object["preventRecursion"] as? Bool == false && object["excludeRecursion"] as? Bool == true)
        let copy = try #require(try StoryWorldBookEntry.importSillyTavernJSON(data).first)
        #expect(copy.spoilerGuard && copy.triggers.messageDepth == false && copy.scanDepth == 9)
        #expect(copy.preventRecursion && copy.triggers.excludeRecursion == false)
        #expect(copy.triggers.sticky == 3 && copy.triggers.delay == 2 && copy.probability == 91)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains(item.id) && !text.contains("analysisHistory") && !text.contains("sourceEntryID"))
    }

    @Test func optionalAuthorNotesDoNotReintroduceOldAliasesOtherEntriesOrConnectionData() throws {
        let raw = Data(#"""
        {"bookNote":"PRIVATE_BOOK","entries":[{"content":"公开","keys":["原词"],"authorMemo":"keep",
         "extensions":{"custom":{"palette":["green",8],"url":"PRIVATE_URL","apiKey":"PRIVATE_CONNECTION"},
                       "scan_depth":18,"speakerID":"PRIVATE_BINDING","script":"PRIVATE_SCRIPT"},
         "originalData":{"entries":["PRIVATE_LORE"]}},{"content":"PRIVATE_SIBLING"}]}
        """#.utf8)
        let first = try #require(try StoryTavernCardParser.parseStandaloneWorldBook(data: raw).first)
        var item = StoryWorldBookRecord(entry: first, sessionID: nil)
        item.scanDepth = 5
        item.keywords = ["新词"]
        let reopened = try JSONDecoder().decode(StoryWorldBookRecord.self, from: JSONEncoder().encode(item))
        #expect(reopened.hasPortableAuthorFields)
        let minimal = try StoryWorldBookJSON.encode([reopened], extras: false)
        #expect(!String(decoding: minimal, as: UTF8.self).contains("authorMemo"))
        let enriched = try StoryWorldBookJSON.encode([reopened], extras: true)
        let text = String(decoding: enriched, as: UTF8.self)
        #expect(!text.contains("PRIVATE") && !text.contains("原词") && !text.contains("scan_depth"))
        let object = try #require(try inspect(enriched)["0"])
        let ext = try #require(object["extensions"] as? Object)
        let custom = try #require(ext["custom"] as? Object)
        #expect(object["authorMemo"] as? String == "keep" && (custom["palette"] as? [Any])?.count == 2)
        #expect(object["key"] as? [String] == ["新词"] && object["scanDepth"] as? Int == 5)
    }

    @Test func oneOwnerAndOneGroupAreEnforcedBeforeBuildingAnyJSON() throws {
        var cast = StoryCast(playerName: "Player", characterName: "same")
        cast.add(.init(name: "same"))
        cast.members[0].card.sourceID = "PRIVATE_CARD_ID"
        cast.personas.append(.init(name: "Player"))
        let current = session(cast)
        let global = row("global", .global, current, group: "same")
        let local = row("local", .session, current)
        let loose = row("loose", .session, current)
        let actor = row("actor", .speaker(cast.members[0].id), current, group: "same")
        let persona = row("persona", .persona(cast.personaID), current)
        let card = row("shared", .sharedCard("PRIVATE_CARD_ID"), current)
        let other = row("other", .speaker(cast.members[1].id), current, group: "same")
        let second = row("another", .persona(cast.personas[1].id), current)
        let foreign = row("foreign", .session, session(cast))
        var malformed = global
        malformed.triggers?.speakerID = cast.members[0].id
        let rows = [global, local, loose, actor, persona, card, other, second, foreign, malformed]
        let source = Source(session: current, entries: rows, groups: [local.id: " same "])
        #expect(source.entries.map(\.content) == ["global","local","loose","actor","persona","shared"])
        #expect(Source(session: nil, entries: rows, groups: [:]).entries == [global])
        #expect(source.groups(for: .session) == [.all, .ungrouped, .named("same")])
        #expect(source.matching(owner: .session, group: .ungrouped) == [loose])
        for id in [global.id, loose.id, actor.id, persona.id, card.id, other.id, second.id, foreign.id] {
            #expect(throws: StoryWorldBookExportError.self) {
                try source.preview(owner: .session, group: .named("same"), selecting: [local.id, id], includeAuthorFields: true)
            }
        }
        let review = try source.preview(owner: actor.worldBookOwner, group: .named("same"), selecting: [actor.id], includeAuthorFields: true)
        let text = String(decoding: review.data, as: UTF8.self)
        #expect(!text.contains(actor.id) && !text.contains(current.id.uuidString) && !text.contains(cast.members[0].id.uuidString))
        #expect(!text.contains("HIDDEN_SOURCE_NAME") && !text.contains("PRIVATE_CARD_ID") && !text.contains("persona"))
        #expect(try source.verified(review) == review.data)
        cast.speakerID = cast.members[1].id
        let next = Source(session: session(cast, id: current.id), entries: rows, groups: [:])
        #expect(throws: StoryWorldBookExportError.self) { try next.verified(review) }
    }

    @Test func storedPreviewRejectsChangedTextOrOwnershipAndIgnoresUnrelatedEdits() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "Player", characterName: "A")
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player", premise: "",
                                               profile: cast.applying(to: .init()))
        let original = row("one", .session, room)
        try await f.store.saveStoryWorldBookEntry(original)
        let source = try await f.store.storyWorldBookExportSource(sessionID: room.id)
        let preview = try await f.store.previewStoryWorldBookExport(from: source, owner: .session, selecting: [original.id])
        try await f.store.saveStoryWorldBookEntry(row("new", .global, room))
        #expect(try await f.store.confirmStoryWorldBookExport(preview) == preview.data)
        await #expect(throws: StoryWorldBookExportError.self) {
            try await f.store.confirmStoryWorldBookExport(preview, legacyGroups: [original.id: "moved"])
        }
        var edited = original
        edited.content = "new text"
        try await f.store.saveStoryWorldBookEntry(edited)
        await #expect(throws: StoryWorldBookExportError.self) { try await f.store.confirmStoryWorldBookExport(preview) }
        try await f.store.saveStoryWorldBookEntry(original)
        var transferred = original
        transferred.triggers?.assignOwner(.persona(cast.personaID))
        try await f.store.saveOwnedStoryWorldBookEntry(transferred, replacing: original, in: room.id)
        await #expect(throws: StoryWorldBookExportError.self) { try await f.store.confirmStoryWorldBookExport(preview) }
    }

    @Test func portablePrivateOriginCannotSilentlyBecomeGlobalAndCanBeReboundAfterReopening() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "Player", characterName: "A")
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player", premise: "",
                                                profile: cast.applying(to: .init()))
        let item = row("private", .speaker(cast.members[0].id), room, group: "Rain")
        try await f.store.saveStoryWorldBookEntry(item)
        let source = try await f.store.storyWorldBookExportSource(sessionID: room.id)
        let review = try await f.store.previewStoryWorldBookExport(from: source, owner: item.worldBookOwner, selecting: [item.id])
        let bytes = try await f.store.confirmStoryWorldBookExport(review)
        await #expect(throws: StoryWorldBookExportError.self) { try await f.service.importTavernWorldBook(data: bytes) }
        #expect(try await f.store.storyWorldBookEntries().isEmpty)
        let imported = try StoryTavernCardParser.parseStandaloneWorldBook(data: bytes)
        #expect(imported.first?.triggers.wasIdentityBound == true && imported.first?.triggers.speakerID == nil)
        await #expect(throws: StoryWorldBookExportError.self) {
            try await f.store.importScopedStoryWorldBook(imported, owner: .persona(UUID()), sessionID: room.id)
        }
        let owner = Owner.persona(cast.personaID)
        let count = try await f.store.importScopedStoryWorldBook(imported, owner: owner, sessionID: room.id)
        #expect(count == 1)
        let reopened = try LibraryStore(root: f.managed)
        let copy = try await reopened.storyWorldBookExportSource(sessionID: room.id)
        let selected = try #require(copy.matching(owner: owner, group: .named("Rain")).first)
        #expect(selected.id != item.id && selected.content == item.content && selected.triggers?.wasIdentityBound == nil)
        #expect(copy.matching(owner: item.worldBookOwner) == [item])
    }
}
