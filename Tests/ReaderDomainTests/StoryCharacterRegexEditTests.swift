import Foundation
import Testing
@testable import ReaderDomain

struct StoryCharacterRegexEditTests {
    private typealias Edit = StoryCharacterRegexEdit
    private typealias Object = [String: Any]

    private var source: Data {
        Data(#"""
        {"data":{"name":"同名","extensions":{
          "regex_scripts":[{"id":"same","scriptName":"动作","findRegex":"x","replaceString":"y",
            "placement":[2],"markdownOnly":true,"future":{"untouched":true}}],
          "SPreset":{"RegexBinding":{"regexes":[
            {"id":"same","scriptName":"绑定","findRegex":"/keep/g","replaceString":"held",
             "markdownOnly":true,"placement":[2]}]}}
        }}}
        """#.utf8)
    }

    private func start(_ service: LibraryService, card: StoryCardFields) async throws -> StorySession {
        var cast = StoryCast(playerName: "玩家")
        cast.add(.init(card: card))
        cast.add(.init(card: card))
        return try await service.startStory(book: nil, roleKind: .original, roleName: "玩家",
                                            premise: "", profile: cast.applying(to: .init()))
    }

    private func rows(_ edit: Edit) throws -> [Object] {
        let ids = try #require(edit.access["ids"] as? [String])
        return zip(edit.originals, ids).map { pair in
            var row = StoryCardJSONWriter.portableRule(pair.0)
            row["id"] = pair.1
            return row
        }
    }

    @Test func routedSaveChangesOnlyTheSelectedCopyAndRetainsBoundTail() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        var fields = try await archive.importCard(source).fields
        fields.helperScripts = [.init(id: "demo", name: "保留", content: "inert", enabled: true)]
        fields.helperScriptsAllowed = true
        let session = try await start(f.service, card: fields)
        let roster = try #require(session.profile?.cast)
        let selected = try #require(session.selectingGroupMember(roster.members[1].id))
        let edit = try #require(await Edit.capture(selected))
        #expect(edit.memberNumber == 2 && edit.originals.count == 1)
        var list = try rows(edit)
        list[0]["replaceString"] = "z"
        list[0]["runOnEdit"] = true
        list.append(["scriptName": "第二条", "findRegex": "/q/g", "replaceString": "p",
                     "placement": [2], "markdownOnly": true])
        let changes = try edit.replacement(list, avatar: edit.avatar, revision: edit.revision)
        #expect(try edit.differs(changes))
        #expect(changes[1].scriptID != nil)
        try await edit.checkCurrent(using: f.service)
        let saved = try await edit.save(changes, using: f.service)
        #expect(saved.speakerID == roster.members[0].id && saved.profile?.cast?.members[0] == roster.members[0])
        let projected = try #require(edit.projected(saved))
        let updated = try #require(projected.speakerCard)
        #expect(projected.speakerID == roster.members[1].id && projected.isSameCast(as: saved))
        #expect(updated.regexRules == changes + [fields.regexRules[1]])
        #expect(updated.helperScriptsAllowed == true && updated.enabledHelperScripts == fields.helperScripts)
        let pipeline = StoryRegexPipeline().addingPresetRules(updated.regexRules, origin: .card)
        #expect(pipeline.displayText("xx qq keep") == "zx pp held")
        let next = try #require(await Edit.capture(projected))
        #expect(next.revision != edit.revision && next.originals.count == 2)
        let encoded = try JSONSerialization.data(withJSONObject: list)
        let repeated = try await next.replacement(data: encoded, avatar: next.avatar, revision: next.revision)
        #expect(try next.differs(repeated) == false)
        let cleared = try await next.save([], using: f.service)
        let reopened = try await f.store.storyCastSnapshot(session.id)
        #expect(reopened == cleared)
        #expect(reopened.profile?.cast?.members[1].card.regexRules == [fields.regexRules[1]])
        let sourceID = try #require(fields.sourceID)
        #expect(try await archive.original(id: sourceID) == source)
    }

    @Test func reviewCannotOverwriteConcurrentCastChangesOrResolveAnotherParticipant() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let fields = try StoryTavernCardParser.parse(data: source).fields
        let session = try await start(f.service, card: fields)
        var roster = try #require(session.profile?.cast)
        let edit = try #require(await Edit.capture(session))
        let peer = try #require(session.selectingGroupMember(roster.members[1].id))
        let other = try #require(await Edit.capture(peer))
        #expect(throws: StoryTavernRegexBridge.Failure.stale) {
            try edit.replacement([], avatar: other.avatar, revision: edit.revision)
        }
        #expect(throws: StoryTavernRegexBridge.Failure.stale) {
            try edit.replacement([], avatar: edit.avatar, revision: other.revision)
        }
        roster.members[0].card.setRegexEnabled(false, at: 0)
        let changed = try await f.service.updateStoryCast(roster, expected: session)
        await #expect(throws: StoryTavernRegexBridge.Failure.stale) { try await edit.checkCurrent(using: f.service) }
        await #expect(throws: StoryTurnError.staleCount) { try await edit.save([], using: f.service) }
        #expect(try await f.store.storyCastSnapshot(session.id) == changed)
    }

    @Test func missingAndRepeatedIdentifiersKeepRawValuesAcrossNoOpAndReorder() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var card = StoryCastMember(name: "同名").card
        let originalIDs: [String?] = [nil, "character:0", "duplicate", "duplicate"]
        for id in originalIDs {
            card.regexRules.append(.init(name: "规则", pattern: "x", replacement: "y", enabled: true,
                                         stages: [.display], placement: [2], scriptID: id))
        }
        let session = try await start(f.service, card: card)
        let edit = try #require(await Edit.capture(session))
        let list = try rows(edit)
        let ids = list.compactMap { $0["id"] as? String }
        #expect(Set(ids).count == 4 && ids[1] == "character:0" && ids[2] == "duplicate")
        let unchanged = try edit.replacement(list, avatar: edit.avatar, revision: edit.revision)
        #expect(try edit.differs(unchanged) == false)
        #expect(unchanged[0].scriptID == nil && unchanged[0].runOnEdit == nil)
        let reversed = try edit.replacement(Array(list.reversed()), avatar: edit.avatar, revision: edit.revision)
        #expect(reversed == Array(unchanged.reversed()))
        #expect(throws: StoryTavernRegexBridge.Failure.invalid) {
            try edit.replacement([list[0], list[0]], avatar: edit.avatar, revision: edit.revision)
        }
    }

    // An imported row with no selected placement may travel back unchanged
    // beside an edited rule. It must neither block that edit nor start matching.
    @Test func untouchedEmptyPlacementSurvivesScopedEditsAndOldSnapshots() async throws {
        let row: Object = ["findRegex": "/west/g", "replaceString": "wrong", "markdownOnly": true, "placement": [Int]()]
        let idle = try #require(StoryTavernCardParser.regexRule(row))
        let active = StoryRegexRule(name: "port", pattern: "/west/g", replacement: "old", enabled: true,
                                    stages: [.display], placement: [2], scriptID: "port")
        var card = StoryCastMember(name: "Kai").card
        card.regexRules = [idle, active]
        var cast = StoryCast(playerName: "Ada")
        cast.add(.init(card: card))
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
            roleName: "Ada", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
        let edit = try #require(await Edit.capture(session))
        var list = try rows(edit)
        list[1]["replaceString"] = "new"
        let changed = try edit.replacement(list, avatar: edit.avatar, revision: edit.revision)
        #expect(changed.first == idle && changed.last?.replacement == "new")
        #expect(StoryRegexPipeline().addingPresetRules(changed, origin: .card).displayText("west") == "new")
        list[0].removeValue(forKey: "id")
        let anonymous = try edit.replacement(list, avatar: edit.avatar, revision: edit.revision)
        #expect(anonymous == changed)
        var legacy = row
        legacy.removeValue(forKey: "placement")
        let snapshot = try #require(StoryTavernCardParser.regexRule(legacy))
        #expect(StoryCardJSONWriter.sameRuleIgnoringSwitch(idle, snapshot, legacy: false))
        #expect(!StoryCardJSONWriter.sameRuleIgnoringSwitch(active, snapshot, legacy: false))
    }

    @Test func rejectMalformedScriptsWithoutChangingLiveRules() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let fields = try StoryTavernCardParser.parse(data: source).fields
        let session = try await start(f.service, card: fields)
        let edit = try #require(await Edit.capture(session))
        let original = try #require(rows(edit).first)
        let edits: [Object] = [
            ["scope": "global"], ["future": 1], ["runOnEdit": 1], ["placement": [true]],
            ["placement": [] as [Int]], ["placement": [99]], ["findRegex": "/[/g"],
            ["minDepth": 5, "maxDepth": 1], ["substituteRegex": 3]
        ]
        for patch in edits {
            let row = original.merging(patch) { _, new in new }
            #expect(throws: StoryTavernRegexBridge.Failure.self) {
                try edit.replacement([row], avatar: edit.avatar, revision: edit.revision)
            }
        }
        #expect(try await f.store.storyCastSnapshot(session.id) == session)
    }

    @Test func legacySplitRequiresVerifiedSourceAndValidSpeaker() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let missing = StoryCharacterCardArchive(root: f.root.appendingPathComponent("empty"))
        var fields = try await archive.importCard(source).fields
        fields.boundRegexCount = nil
        fields.setRegexEnabled(false, at: 0)
        var session = try await start(f.service, card: fields)
        #expect(await Edit.capture(session, archive: missing) == nil)
        let edit = try #require(await Edit.capture(session, archive: archive))
        #expect(edit.originals.count == 1 && !edit.originals[0].enabled)
        let player = session.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(await Edit.capture(player, archive: archive) == nil)
        session.isNarratorGeneration = true
        #expect(await Edit.capture(session, archive: archive) == nil)
        session.isNarratorGeneration = false
        session.profile?.cast?.members[0].card.regexRules.reverse()
        #expect(await Edit.capture(session, archive: archive) == nil)
    }

    @Test func exportPreservesUnknownFieldsAndRejectsSilentMetadataReversion() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let fields = try await archive.importCard(source).fields
        let session = try await start(f.service, card: fields)
        let edit = try #require(await Edit.capture(session))
        var list = try rows(edit)
        list[0]["disabled"] = true
        let toggled = try edit.replacement(list, avatar: edit.avatar, revision: edit.revision)
        let first = try await edit.save(toggled, using: f.service)
        let current = try #require(first.speakerCard)
        let export = try await archive.exportEditedCard(current)
        #expect(String(decoding: export.data, as: UTF8.self).contains("untouched"))
        #expect(try StoryTavernCardParser.parse(data: export.data).regexRules == current.regexRules)
        let next = try #require(await Edit.capture(first))
        list[0]["minDepth"] = 3
        let changed = try next.replacement(list, avatar: next.avatar, revision: next.revision)
        let updated = try await next.save(changed, using: f.service)
        let edited = try #require(updated.speakerCard)
        await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
            try await archive.exportEditedCard(edited)
        }
        let portable = try await archive.exportEditedCard(edited, preservingOriginal: false)
        #expect(try StoryTavernCardParser.parse(data: portable.data).regexRules == edited.regexRules)
    }
}
