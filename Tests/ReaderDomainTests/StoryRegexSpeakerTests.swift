import Foundation
import Testing
@testable import ReaderDomain

struct StoryRegexSpeakerTests {
    private func roster(_ stages: [StoryRegexRule.Stage] = [.display, .source, .promptHistory]) -> StoryCast {
        var cast = StoryCast(playerName: "Player", characterName: "Ash", isPureTavern: true)
        cast.add(.init(name: "Brook"))
        cast.members[1].card.nickname = "Bee"
        for index in cast.members.indices {
            cast.members[index].card.regexRules = [
                .init(name: "speaker", pattern: "/hit/g", replacement: "{{char}}-hit",
                      enabled: true, stages: stages, placement: [1, 2], runOnEdit: true)
            ]
        }
        return cast
    }

    private func room(_ cast: StoryCast) -> StorySession {
        StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Room", roleKind: .original,
                     roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(),
                     profile: cast.applying(to: .init()))
    }

    private func shared() -> StoryRegexPipeline {
        StoryRegexPipeline().addingPresetRules([
            .init(name: "shared", pattern: "/token/g", replacement: "hit", enabled: true,
                  stages: [.display, .source, .promptHistory], placement: [1, 2], runOnEdit: true)
        ])
    }

    private func rules(_ session: StorySession) -> StoryRegexPipeline {
        let values = StoryRegexPipeline.macroValues(user: session.playerName, character: session.characterName, variables: [:])
        return shared().addingSpeakerRules(for: session, macros: values)
    }

    private func message(_ id: UUID?, name: String?, kind: StoryMessageKind = .pair, sequence: Int = 1) -> StoryTurn {
        StoryTurn(id: UUID(), sequence: sequence, action: "token", narration: "token",
                  envelope: .init(kind: kind, speaker: name, speakerID: id))
    }

    @Test func pairedDisplayAndEditingUseTheSavedSpeakerOnceEvenWhenAbsent() {
        var cast = roster()
        let saved = cast.members[1].id
        cast.setPresent(false, id: saved)
        let session = room(cast)
        let pipeline = rules(session)
        let turn = message(saved, name: "Ash")
        let author = pipeline.forHistory(turn)
        #expect(pipeline.displayText("token") == "Ash-hit")
        #expect(author.displayAction(turn.action) == "Bee-hit")
        #expect(author.displayText(turn.narration) == "Bee-hit")
        #expect(pipeline.foldedPlayerText(turn, depth: 0, visibleMessageDepth: 1) == "Bee-hit")
        #expect(author.editedSource("token", placement: .action) == "Bee-hit")
        #expect(author.editedSource("token", placement: .narration) == "Bee-hit")
        #expect(turn.action == "token" && turn.narration == "token")
        let prior = pipeline.cacheFingerprint
        cast.members[1].card.regexRules = [.init(name: "hide", pattern: "/hit/g", replacement: "",
            enabled: true, stages: [.display], placement: [1], runOnEdit: false)]
        let revised = rules(room(cast))
        #expect(revised.cacheFingerprint != prior)
        #expect(revised.foldedPlayerText(turn, depth: 0, visibleMessageDepth: 1) == nil)
    }

    @Test func staleAmbiguousNarratorAndReportedAuthorsDoNotBorrowCardRules() {
        var cast = roster()
        let a = cast.members[0].id
        let b = cast.members[1].id
        let legacy = message(nil, name: "bRoOk")
        let pipeline = rules(room(cast))
        #expect(pipeline.forHistory(legacy).displayText("token") == "Bee-hit")
        #expect(pipeline.forHistory(message(nil, name: "Bee")).displayText("token") == "Bee-hit")
        for row in [message(nil, name: nil), message(UUID(), name: "Ash"), message(nil, name: "Unknown"),
                    message(a, name: "Ash", kind: .narrator), message(a, name: "Ash", kind: .user)] {
            #expect(pipeline.forHistory(row).displayText("token") == "hit")
            #expect(pipeline.forHistory(row).editedSource("token", placement: .action) == "hit")
        }
        cast.add(.init(name: "Brook"))
        cast.members[0].card.nickname = "转述"
        let session = room(cast)
        let duplicate = rules(session)
        #expect(duplicate.forHistory(legacy).displayText("token") == "hit")
        #expect(duplicate.forHistory(message(b, name: "Brook")).displayText("token") == "Bee-hit")
        let restricted = StoryTurn(id: UUID(), sequence: 1, action: "", narration: "private",
            envelope: .init(kind: .assistant, speaker: "Bee", speakerID: b, replyHearing: [a.uuidString: .report("token")]))
        let report = session.heardTurn(restricted)
        #expect(report.isHearingProjection && report.speakerName == "转述")
        #expect(duplicate.forHistory(report).displayText("token") == "hit")
    }

    @Test func requestHistoryOpeningAndPlayerDepthFollowTheirOriginalSpeaker() {
        var cast = roster([.promptHistory])
        let a = cast.members[0].id
        let b = cast.members[1].id
        cast.speakerID = b
        cast.rememberOpeningIdentities()
        cast.speakerID = a
        cast.members[1].card.regexRules.append(.init(name: "depth", pattern: "/token/g", replacement: "old",
            enabled: true, stages: [.display], placement: [1, 2], minDepth: 1, runOnEdit: false))
        var session = room(cast)
        session.customOpening = "token"
        let turn = message(b, name: "Bee")
        let narrator = message(nil, name: "旁白", kind: .narrator, sequence: 2)
        let brief = StorySceneBrief(session: session, turns: [turn, narrator], memory: .empty, action: "token",
                                    regex: shared(), regexMacros: ["char": session.characterName])
        let messages = brief.history.map(\.content)
        #expect(messages.filter { $0.contains("Bee-hit") }.count == 3)
        #expect(messages.filter { $0.contains("Ash-hit") }.count == 1)
        #expect(messages.contains("hit"))
        #expect(brief.regex.hasDisplayDepthFilter)
        let actor = StoryRegexPipeline().addingSpeakerRules(for: session, macros: [:]).forHistory(turn)
        let depths = StoryRegexPipeline.visibleMessageDepths(in: [turn])[turn.sequence]
        #expect(actor.displayAction(turn.action, depth: 0, visibleMessageDepth: depths.action) == "old")
        #expect(actor.displayText(turn.narration, depth: 0, visibleMessageDepth: depths.narration) == "token")
    }

    @Test func dialogueExportAndLocalRecallRespectTheAuthorWhileArchiveKeepsSource() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = roster([.display, .promptHistory])
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                      premise: "", profile: cast.applying(to: .init()))
        let speaker = try #require(session.selectingGroupMember(cast.members[1].id))
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let draft = try await f.service.prepareStoryGeneration(session: speaker, expectedCount: 0,
            action: "token", configuration: .init(endpoint: endpoint, model: "fixture"))
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "token" }
        #expect(turn.speakerID == cast.members[1].id)
        let pipeline = rules(session)
        let hits = try await StoryVectorMemory.recall(sessionID: session.id, turns: [turn], action: "Bee-hit",
            topK: 1, store: f.store, provider: LocalStoryEmbedding(preserveRemoteIndex: true), regex: pipeline)
        #expect(hits.first?.excerpt == "Bee-hit")
        _ = try await f.service.writeStoryMessage("token", kind: .narrator, session: session, after: turn)
        let visible = try await f.store.exportStoryChat(sessionID: session.id, mode: .visibleDialogue, display: pipeline)
        let lines = String(decoding: visible, as: UTF8.self).split(separator: "\n")
        let exported = try lines.dropFirst().map { line -> String in
            let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            return row?["mes"] as? String ?? ""
        }
        #expect(exported == ["Bee-hit", "Bee-hit", "hit"])
        let raw = try await f.store.exportStoryChat(sessionID: session.id, mode: .complete, display: pipeline)
        let json = String(decoding: raw, as: UTF8.self)
        #expect(json.contains("token") && !json.contains("Bee-hit") && !json.contains("Ash-hit"))
    }

    @Test func displayTemplatesRefreshPersonaAndBothVariableScopesWithoutStackingRules() {
        var cast = roster([.display])
        cast.personas[0].description = "traveler"
        let first = room(cast)
        let turn = message(cast.members[1].id, name: "Bee")
        let preset = StoryRegexRule(name: "format", pattern: "/token/g",
            replacement: "{{persona}}/{{getvar::local}}/{{getglobalvar::custom}}/hit",
            enabled: true, stages: [.display], placement: [1, 2], runOnEdit: false)
        let base = StoryRegexPipeline()
        let initial = base.addingDisplayRules(for: first, preset: [preset], variables: ["local": "left"],
                                              globalVariables: ["custom": "first"])
        #expect(initial.forHistory(turn).displayText("token") == "traveler/left/first/Bee-hit")
        cast.personas[0].description = "author"
        let changed = base.addingDisplayRules(for: room(cast), preset: [preset], variables: ["local": "right"],
                                              globalVariables: ["custom": "second"])
        #expect(initial.cacheFingerprint != changed.cacheFingerprint)
        #expect(changed.forHistory(turn).displayAction("token") == "author/right/second/Bee-hit")
        #expect(changed.displayText("token") == "author/right/second/Ash-hit")
        #expect(initial.forHistory(turn).displayText("token") == "traveler/left/first/Bee-hit")
    }
}
