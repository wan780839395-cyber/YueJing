import Foundation
import Testing
@testable import ReaderDomain

struct StoryChatDependencyTests {
    private var sample: Data {
        Data(#"""
        {"character_name":"灯匠","user_name":"旅客","character_id":"private-card-ref","chat_metadata":{"world_info":["东港","东港",{"name":"西港"}],"extensions":{"tavern_helper":{"scripts":["inert-private-script"]},"regex_scripts":[]},"variables":{"preset":"private-variable","nested":{"quick_reply_sets":true}},"private-field-name":"private-note"}}
        {"name":"旅客","is_user":true,"mes":"private-prose","extra":{"image":"https://example.invalid/private-image?key=private-key"}}
        {"name":"灯匠","mes":"private-answer","original_avatar":"private-avatar","swipes":["private-answer","private-other"],"swipe_info":[{"extra":{"quick_reply_sets":["private-button"]}},{"extra":{"preset":"private-preset"}},null]}
        {"name":"船夫","mes":"private-last","extra":{"other_extension":{"file":"ignored"}}}
        """#.utf8)
    }

    private func selectedCard() throws -> StoryTavernCard {
        try StoryTavernCardParser.parse(data: Data(#"""
        {"name":"东港掌灯人","character_book":{"name":"东港","entries":[{"content":"一号灯","constant":true},{"content":"二号灯","enabled":false}]},"extensions":{"regex_scripts":[{"id":"rx","findRegex":"甲","replaceString":"乙"}],"tavern_helper":{"scripts":[{"id":"helper","name":"助手","enabled":true,"content":"inert fixture"}]}}}
        """#.utf8))
    }

    @Test func structuralTraceProjectionOmitsBodiesSecretsAndMetadataKeys() async throws {
        let source = try StoryChatJSONL.inspect(sample)
        let report = try await source.dependencyPreview()
        #expect(report.headerPresent && report.hasHeaderName && report.namedSpeakerCount == 2)
        #expect(source.originalActorNames == ["灯匠", "船夫"])
        #expect(report.variableCount == 2 && report.declaredWorldBookLabels == 2 && report.unclassified == 3)
        let rows = Dictionary(uniqueKeysWithValues: report.traces.map { ($0.kind, $0) })
        #expect(rows[.card]?.locations == [.header])
        #expect(rows[.worldBook]?.locations == [.metadata])
        #expect(rows[.avatar]?.locations == [.message])
        #expect(rows[.quickReply]?.locations == [.candidate])
        #expect(rows[.preset]?.locations == [.candidate])
        #expect(rows[.plugin]?.populated == 1 && rows[.helper]?.populated == 1)
        #expect(rows[.media]?.populated == 1 && rows[.regex]?.emptyOrUnclear == 1)
        let projected = String(reflecting: report)
        #expect(!projected.contains("private-") && !projected.contains("example.invalid"))
        #expect(!projected.contains("灯匠") && !projected.contains("西港"))
        #expect(source.messageCount == 3 && source.alternateCount == 1)
    }

    @Test func namesFallbacksAndUntrustedStringsAreNotDependencies() async throws {
        let source = try StoryChatJSONL.inspect(Data(#"{"is_user":true,"mes":"world_info: plugin, image, character_book, scripts","extra":{"reasoning":"tavern_helper"}}"#.utf8))
        let empty = try await source.dependencyPreview()
        #expect(empty.traces.isEmpty && !empty.hasHeaderName && !empty.headerPresent && empty.namedSpeakerCount == 0)
        let unused = try StoryChatJSONL.inspect(Data(#"""
        {"character_name":"unused","chat_metadata":{"extensions":null,"world_book":"","variables":{"regex_scripts":"ignored","plugins":{"world_info":"ignored"}}}}
        {"name":"旁白","mes":"聊天","extra":{"type":"narrator"}}
        """#.utf8))
        let ambiguous = try await unused.dependencyPreview()
        #expect(!ambiguous.hasHeaderName && ambiguous.headerPresent && ambiguous.namedSpeakerCount == 0)
        #expect(ambiguous.declaredWorldBookLabels == 0 && ambiguous.variableCount == 2)
        #expect(ambiguous.traces.map(\.kind) == [.worldBook, .plugin])
        #expect(ambiguous.traces.allSatisfy { $0.populated == 0 && $0.emptyOrUnclear == 1 })
    }

    @Test func selectedCardBookAndUnbindingPreviewAgreeWithActualImportedScope() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(sample)
        let report = try await source.dependencyPreview()
        let card = try selectedCard()
        var roster = StoryCast(playerName: source.playerName, characterName: source.characterName)
        roster.add(.init(name: "船夫"))
        let actor = roster.members[0].id
        let links = [actor: StoryChatDependencyPreview.Card(card)]
        #expect(report.selection(in: roster, linked: links).bound == 0)
        roster.members[0].card = card.fields
        let included = report.selection(in: roster, linked: links)
        #expect(included.bound == 1 && included.unbound == 1 && included.labelsInSelectedSources == 1)
        #expect(included.entries == 2 && included.enabledEntries == 1 && included.helpers == 1 && included.regexRules == 1)
        let first = try await f.store.importStoryChat(source, title: "甲", cast: roster)
        #expect(first.profile?.tavernCard?.enabledHelperScripts.isEmpty == true)
        #expect(try await f.store.storyWorldBookEntries(sessionID: first.id).count == included.entries)
        let turns = try await f.store.storyTurns(sessionID: first.id)
        #expect(turns.first?.speakerName == "灯匠" && turns.first?.speakerID == actor)
        roster.members[0].includeWorldBook = false
        let excluded = report.selection(in: roster, linked: links)
        #expect(excluded.included == 0 && excluded.embedded == 1 && excluded.entries == 0)
        #expect(excluded.labelsInSelectedSources == 0 && excluded.bound == 1)
        let second = try await f.store.importStoryChat(source, title: "乙", cast: roster)
        #expect(try await f.store.storyWorldBookEntries(sessionID: second.id).isEmpty)
        #expect(try await f.store.storyWorldBookEntries().isEmpty)
        #expect(report.selection(in: roster, linked: [:]).unbound == 2)
    }

    @Test func directedRelationshipsUseIDsAndDoNotFollowUnrelatedActorsOrPersonaSwitches() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let card = try selectedCard()
        let id = try #require(card.sourceID)
        var cast = StoryCast(playerName: "原身份")
        cast.add(.init(card: card.fields))
        let source = cast.members[0].id
        let peer = StoryCastMember(name: "东港掌灯人")
        cast.add(peer)
        let player = cast.personaID
        try cast.saveRelationship(.init(source: peer.id, target: .member(source), note: "同窗"))
        try cast.saveRelationship(.init(source: source, target: .persona(player), note: "见证人"))
        try cast.saveRelationship(.init(source: peer.id, target: .persona(player), note: "无关备注"))
        var event = StoryCanonEventAnchor(chapterTitle: "灯影", summary: "事件内容不应复制")
        try cast.bindChapter(event, to: source)
        event.chapterTitle = "渡口灯影"
        try cast.bindChapter(event, to: source)
        try cast.bindChapter(.init(chapterTitle: "其他章节", summary: ""), to: peer.id)
        #expect(throws: StoryLaunchError.self) {
            try cast.saveRelationship(.init(source: source, target: .member(source), note: "错误"))
        }
        cast.members[0].card.name = "灯使"
        cast.members.reverse()
        cast.setPresent(false, id: peer.id)
        cast.reusePlayer(.init(name: "新身份"))
        let saved = try await f.service.startStory(book: nil, roleKind: .original, roleName: "", premise: "",
                                                   profile: cast.applying(to: .init()))
        let rows = try await f.service.storyCardConnections(for: id)
        let row = try #require(rows.first)
        #expect(row.openingSpeaker == true && row.chapterTitle == nil)
        #expect(row.chapters.map(\.title) == ["渡口灯影"] && row.chapters.first?.actor == "灯使")
        #expect(!String(reflecting: row).contains("事件内容不应复制"))
        #expect(row.relationships.map(\.note) == ["同窗", "见证人"])
        #expect(row.relationships.first?.source == "东港掌灯人" && row.relationships.first?.target == "灯使")
        #expect(row.relationships.last?.target == "原身份" && row.relationships.last?.player == true)
        #expect(saved.playerName == "新身份" && !saved.castPrompt.contains("见证人"))
        cast.removeMember(id: peer.id)
        #expect(cast.relationships?.map(\.note) == ["见证人"])
        #expect(cast.chapterBindings?.map(\.chapterTitle) == ["渡口灯影"])
        cast.removePersona(id: player)
        #expect(cast.relationships?.isEmpty == true && cast.isValid)
    }

    @Test func forkRestoresOnlyRelationshipRecordedBeforeTheCopiedBoundary() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let card = try selectedCard()
        let id = try #require(card.sourceID)
        var cast = StoryCast(playerName: "旅人")
        cast.add(.init(card: card.fields))
        let link = StoryCastRelationship(source: cast.members[0].id, target: .persona(cast.personaID), note: "儿时玩伴")
        try cast.saveRelationship(link)
        try cast.bindChapter(.init(chapterTitle: "旧章", summary: ""), to: link.source)
        let parent = try await f.service.startStory(book: nil, roleKind: .original, roleName: "", premise: "",
                                                    profile: cast.applying(to: .init()))
        _ = try await f.service.writeStoryMessage("渡口起风", kind: .narrator, session: parent, after: nil)
        try cast.saveRelationship(.init(id: link.id, source: link.source, target: link.target, note: "成年重逢"))
        try cast.bindChapter(.init(chapterTitle: "新章", summary: ""), to: link.source)
        _ = try await f.service.updateStoryCast(cast, expected: parent)
        let child = try await f.service.forkStory(sessionID: parent.id, after: 0, expectedCount: 1)
        #expect(child.profile?.cast?.relationships == [link])
        #expect(child.profile?.cast?.chapterBindings?.map(\.chapterTitle) == ["旧章"])
        let rows = try await f.service.storyCardConnections(for: id)
        #expect(rows.first { $0.id == child.id }?.relationships.first?.note == "儿时玩伴")
        #expect(rows.first { $0.id == parent.id }?.relationships.first?.note == "成年重逢")
    }

    @Test func oldImportWithoutSnapshotCannotGiveEarlierBranchFutureRelationship() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let chat = try StoryChatJSONL.inspect(Data(#"{"name":"船夫","mes":"灯未亮"}"#.utf8))
        let parent = try await f.store.importStoryChat(chat, title: "旧聊天")
        var cast = StoryCast(session: parent)
        try cast.saveRelationship(.init(source: cast.members[0].id, target: .persona(cast.personaID), note: "后来相识"))
        try cast.bindChapter(.init(chapterTitle: "未来章", summary: ""), to: cast.members[0].id)
        let saved = try await f.service.updateStoryCast(cast, expected: parent)
        let child = try await f.service.forkStory(sessionID: parent.id, after: 0, expectedCount: 1)
        #expect(saved.profile?.cast?.relationships?.count == 1)
        #expect(child.profile?.cast?.relationships == nil && child.characterName == "船夫")
        #expect(child.profile?.cast?.chapterBindings == nil)
        let raw = #"{"cast":{"relationships":[{"note":"late"}],"unknown":{"other":true}},"future":42}"#
        let filtered = try #require(try StoryCast.omittingUnrecordedRelationships(from: raw))
        #expect(!filtered.contains("late") && filtered.contains("future") && filtered.contains("unknown"))
    }
}
