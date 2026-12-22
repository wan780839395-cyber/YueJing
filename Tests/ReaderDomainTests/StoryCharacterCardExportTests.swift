import Foundation
import Testing
import ZIPFoundation
@testable import ReaderDomain

struct StoryCharacterCardExportTests {
    private typealias Object = [String: Any]

    private func object(_ data: Data) throws -> Object {
        try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    @Test func editedV3PreservesOriginalAndPrivateBindings() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let original = Data([0xef, 0xbb, 0xbf]) + Data(#"""
        {"spec":"chara_card_v3","spec_version":"3.0","name":"岸灯","nickname":"旧称","customTop":"保留",
         "data":{"name":"岸灯","nickname":"旧称","creator":"作者","creator_notes":"原注",
         "creator_notes_multilingual":{"zh":"原译注"},"tags":["夜",null,5],
         "first_mes":"  初遇{{user}}  ","alternate_greetings":["一","二"],"group_only_greetings":["群原"],
         "extensions":{"future":{"marks":[true,null,9]},"depth_prompt":{"prompt":"深度","role":"system","extra":"原值"}},
         "character_book":{"name":"原卡书","entries":[{"keys":["桥"],"content":"桥灯","extra":7}]}}}
        """#.utf8)
        let source = try await archive.importCard(original)
        let id = try #require(source.sourceID)
        let templates = try await archive.keepPlayer(.init(name: "卡内身份", description: "卡内私密描述"), for: id)
        let defaultID = try #require(templates.first?.id)
        try await archive.setDefaultPlayer(defaultID, for: id)
        var cast = StoryCast(playerName: "局内玩家", persona: "身份私密描述")
        var member = StoryCastMember(card: source.fields, includeWorldBook: false)
        let profileID = UUID()
        member.modelProfileID = profileID
        member.speechVoiceID = "local-voice-marker"
        member.privateKnowledge = [.init(text: "讲者独有知识")]
        cast.add(member)
        cast.add(.init(name: "另一个人物"))
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "局内玩家",
                                                     premise: "局内背景", profile: cast.applying(to: .init()),
                                                     customOpening: source.firstMessage)
        var edited = StoryCast(session: session)
        var fields = edited.members[0].card
        #expect(!fields.hasEmbeddedBook)
        fields.name = "渡灯"
        fields.nickname = nil
        fields.creator = "修订者"
        fields.characterVersion = "2.1"
        fields.description = "  改后描述  "
        fields.personality = "文静"
        fields.scenario = "河边"
        fields.mesExample = "<START>\n{{char}}: 来了。"
        fields.firstMessage = "\n新开场 {{user}}  "
        fields.alternateGreetings = ["", "第一行\n第二行"]
        fields.groupOnlyGreetings = ["群聊一", "群聊二"]
        fields.systemPrompt = "新系统提示"
        fields.postHistoryInstructions = "新后置提示"
        edited.members[0].card = fields
        let saved = try await f.service.updateStoryCast(edited, expected: session)
        let current = try #require(saved.speakerCard)
        let file = try await archive.exportEditedCard(current)
        #expect(file.usedOriginal && file.version == "V3" && file.includesOriginalBook)
        let card = try StoryTavernCardParser.parse(data: file.data)
        #expect(card.name == "渡灯" && card.nickname == nil && card.creator == "修订者" && card.characterVersion == "2.1")
        #expect(card.description == fields.description && card.personality == fields.personality && card.scenario == fields.scenario)
        #expect(card.firstMessage == fields.firstMessage && card.mesExample == fields.mesExample)
        #expect(card.alternateGreetings == fields.alternateGreetings && card.groupOnlyGreetings == ["群聊一", "群聊二"])
        #expect(card.systemPrompt == fields.systemPrompt && card.postHistoryInstructions == fields.postHistoryInstructions)
        #expect(card.worldBookEntries.map(\.content) == ["桥灯"] && card.depthPrompt == source.depthPrompt)
        let root = try object(file.data)
        let body = try #require(root["data"] as? Object)
        #expect(root["name"] as? String == "渡灯" && root["customTop"] as? String == "保留")
        #expect(root["nickname"] == nil && body["nickname"] == nil)
        #expect(body["creator_notes_multilingual"] as? [String: String] == ["zh": "原译注"])
        let tags = try #require(body["tags"] as? [Any])
        #expect(tags.count == 3 && tags[1] is NSNull && tags[2] as? Int == 5)
        let ext = try #require(body["extensions"] as? Object)
        let future = try #require(ext["future"] as? Object)
        let marks = try #require(future["marks"] as? [Any])
        #expect(marks.count == 3 && marks[1] is NSNull && marks[2] as? Int == 9)
        #expect((ext["depth_prompt"] as? Object)?["extra"] as? String == "原值")
        let text = String(decoding: file.data, as: UTF8.self)
        for absent in ["局内玩家", "身份私密描述", "卡内身份", "讲者独有知识", "局内背景", "local-voice-marker",
                       "另一个人物", profileID.uuidString, id] {
            #expect(!text.contains(absent))
        }
        #expect(try await archive.original(id: id) == original)
        #expect(try await archive.summaries().map(\.id) == [id])
        #expect(try await archive.defaultPlayerID(for: id) == defaultID)
        #expect(try await archive.playerTemplates(for: id) == templates)
        #expect(saved.customOpening == source.firstMessage)
        #expect(try await f.store.storySessions() == [saved])
        #expect(try await f.store.storyWorldBookEntries(sessionID: saved.id).isEmpty)
    }

    @Test func v2RegexSwitchesFollowValidRowsAcrossBothBindings() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let raw = Data(#"""
        {"spec":"chara_card_v2","spec_version":"2.0","nickname":"外层昵称","character_book":{"entries":[]},
         "extensions":{"regex_scripts":[
         {"scriptName":"跳过","findRegex":"","disabled":false,"ignored":1},
         {"scriptName":"同名","id":"same","findRegex":"a","replaceString":"b","runOnEdit":true,"x":9},
         {"scriptName":"同名","id":"same","findRegex":"a","replaceString":"b","disabled":true,"markdownOnly":true}]},
         "data":{"name":"灯","extensions":{"SPreset":{"RegexBinding":{"extra":"留存","regexes":[
         {"scriptName":"同名","id":"same","findRegex":"c","replaceString":"d","disabled":true,"promptOnly":true}]}}}}}
        """#.utf8)
        let original = try await archive.importCard(raw)
        var fields = original.fields
        #expect(fields.regexRules.map(\.enabled) == [true, false, false])
        fields.setRegexEnabled(false, at: 0)
        fields.setRegexEnabled(true, at: 2)
        let exported = try await archive.exportEditedCard(fields)
        let card = try StoryTavernCardParser.parse(data: exported.data)
        #expect(exported.version == "V2" && card.regexRules == fields.regexRules)
        let root = try object(exported.data)
        #expect(root["spec"] as? String == "chara_card_v2" && root["spec_version"] as? String == "2.0")
        let body = try #require(root["data"] as? Object)
        #expect(body["nickname"] as? String == "外层昵称" && body["character_book"] is Object)
        let ext = try #require(body["extensions"] as? Object)
        let rows = try #require(ext["regex_scripts"] as? [Object])
        try #require(rows.count == 3)
        #expect(rows[0]["disabled"] as? Bool == false && rows[0]["ignored"] as? Int == 1)
        #expect(rows[1]["disabled"] as? Bool == true && rows[1]["x"] as? Int == 9)
        #expect(rows[2]["disabled"] as? Bool == true && rows[2]["markdownOnly"] as? Bool == true)
        let preset = try #require(ext["SPreset"] as? Object)
        let binding = try #require(preset["RegexBinding"] as? Object)
        #expect(binding["extra"] as? String == "留存")
        #expect((binding["regexes"] as? [Object])?.first?["disabled"] as? Bool == false)
        let portable = try await archive.exportEditedCard(fields, preservingOriginal: false)
        #expect(try StoryTavernCardParser.parse(data: portable.data).regexRules == fields.regexRules)
    }

    // Editing a switch must not discard its neighbours or reactivate rules missing from an old session.
    @Test func mixedCardRowsKeepSwitchesAndExtensionSlotsAcrossReimport() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let raw = Data(#"""
        {"extensions":{"regex_scripts":[null,{"id":"a","findRegex":"a","replaceString":"b","vendor":5},
          "separator",{"id":"a","findRegex":"a","replaceString":"c","disabled":true}]},
         "data":{"name":"渡口","first_mes":" ","alternate_greetings":["","{{char}}等候{{user}}。"],
          "extensions":{"SPreset":{"RegexBinding":{"regexes":[false,{"findRegex":""},
            {"id":"a","findRegex":"e","replaceString":"f","disabled":true,"placement":[2],"other":[1,2]}]}}}}}
        """#.utf8)
        let imported = try await archive.importCard(raw)
        let id = try #require(imported.sourceID)
        var fields = imported.fields
        #expect(imported.sessionOpening == "{{char}}等候{{user}}。")
        #expect(fields.greetings(group: false).map(\.id) == ["alt-1"])
        try #require(fields.regexRules.map(\.enabled) == [true, false, false])
        #expect(fields.boundRegexCount == 1)
        fields.setRegexEnabled(false, at: 0)
        fields.setRegexEnabled(true, at: 2)
        let file = try await archive.exportEditedCard(fields)
        let copy = try await archive.importCard(file.data)
        #expect(copy.regexRules == fields.regexRules && copy.fields.boundRegexCount == 1)
        #expect(copy.regexRules.map(\.enabled) == [false, false, true])
        let root = try object(file.data)
        let body = try #require(root["data"] as? Object)
        let ext = try #require(body["extensions"] as? Object)
        let regular = try #require(ext["regex_scripts"] as? [Any])
        try #require(regular.count == 4)
        #expect(regular[0] is NSNull && regular[2] as? String == "separator")
        #expect((regular[1] as? Object)?["vendor"] as? Int == 5)
        let preset = try #require(ext["SPreset"] as? Object)
        let binding = try #require(preset["RegexBinding"] as? Object)
        let bound = try #require(binding["regexes"] as? [Any])
        try #require(bound.count == 3)
        #expect(bound[0] as? Bool == false && (bound[1] as? Object)?["findRegex"] as? String == "")
        #expect((bound[2] as? Object)?["other"] as? [Int] == [1, 2])

        var previous = imported.fields
        previous.regexRules = []
        previous.boundRegexCount = 0
        await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
            try await archive.exportEditedCard(previous)
        }
        let local = try await archive.exportEditedCard(previous, preservingOriginal: false)
        #expect(try StoryTavernCardParser.parse(data: local.data).regexRules.isEmpty)
        #expect(try await archive.original(id: id) == raw)
    }

    // The usable placement numbers control execution. Invalid elements are
    // still part of the original file, never an implicit user-input grant.
    @Test func partialPlacementListsStayScopedWhileTheirOriginalSlotsRoundTrip() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let raw = Data(#"""
        {"name":"青","extensions":{"regex_scripts":[
          {"id":"one","findRegex":"/R/g","replaceString":"1","placement":[null,2],"markdownOnly":true},
          {"id":"two","findRegex":"/S/g","replaceString":"2","placement":[null,true,"2"],"markdownOnly":true}]}}
        """#.utf8)
        let original = try await archive.importCard(raw)
        let output = try await archive.exportEditedCard(original.fields)
        let rules = try StoryTavernCardParser.parse(data: output.data).regexRules
        #expect(rules == original.regexRules)
        #expect(rules.first?.placement == [2] && rules.last?.explicitEmptyPlacement == true)
        let pipeline = StoryRegexPipeline().addingPresetRules(rules, origin: .card)
        #expect(pipeline.apply(.display, to: "RS", placement: .action) == "RS")
        #expect(pipeline.apply(.display, to: "RS", placement: .narration) == "1S")
        let root = try StoryChatJSONL.object(output.data)
        let data = try #require(root["data"] as? [String: Any])
        let ext = try #require(data["extensions"] as? [String: Any])
        let rows = try #require(ext["regex_scripts"] as? [[String: Any]])
        let placements = try #require(rows.last?["placement"] as? [Any])
        try #require(placements.count == 3)
        #expect(placements[0] is NSNull && placements[1] as? Bool == true && placements[2] as? String == "2")
    }

    @Test func oldRegularRuleCannotTakeTheSwitchOfAnIdenticalRecoveredBinding() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let raw = Data(#"""
        {"name":"旧卡","extensions":{"regex_scripts":[
          {"id":"same","scriptName":"A","findRegex":"x","replaceString":"y","disabled":true}],
          "SPreset":{"RegexBinding":{"regexes":[null,
            {"id":"same","scriptName":"A","findRegex":"x","replaceString":"y","disabled":true}]}}}}
        """#.utf8)
        let original = try await archive.importCard(raw)
        let id = try #require(original.sourceID)
        var saved = original.fields
        let regular = try #require(saved.regexRules.first)
        // Before the parser upgrade, only the regular list reached the session.
        saved.boundRegexCount = 0
        saved.regexRules = [regular]
        await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
            try await archive.exportEditedCard(saved)
        }
        saved.regexRules.append(regular)
        saved.setRegexEnabled(true, at: 1)
        let reopened = try JSONDecoder().decode(StoryCardFields.self, from: JSONEncoder().encode(saved))
        await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
            try await archive.exportEditedCard(reopened)
        }
        let local = try await archive.exportEditedCard(reopened, preservingOriginal: false)
        let portable = try StoryTavernCardParser.parse(data: local.data)
        #expect(portable.fields.boundRegexCount == 0 && portable.regexRules.map(\.enabled) == [false, true])
        #expect(try await archive.original(id: id) == raw)

        // The inverse old snapshot has only the bound row. Neither a known
        // split nor an archive predating that count can identify both switches.
        let inverse = Data(#"""
        {"name":"旧卡","extensions":{"regex_scripts":["gap",
          {"id":"same","scriptName":"A","findRegex":"x","replaceString":"y","disabled":true}],
          "SPreset":{"RegexBinding":{"regexes":[
            {"id":"same","scriptName":"A","findRegex":"x","replaceString":"y","disabled":true}]}}}}
        """#.utf8)
        let other = try await archive.importCard(inverse)
        let otherID = try #require(other.sourceID)
        var boundOnly = other.fields
        boundOnly.regexRules = [try #require(other.regexRules.last)]
        boundOnly.setRegexEnabled(true, at: 0)
        for count in [1, nil] as [Int?] {
            boundOnly.boundRegexCount = count
            await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
                try await archive.exportEditedCard(boundOnly)
            }
        }
        #expect(try await archive.original(id: otherID) == inverse)
    }

    @Test func helperExportRequiresOptInAndStripsRecognizedCredentials() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        let raw = Data(#"""
        {"spec":"chara_card_v3","spec_version":"3.0","avatar":"media-marker",
         "data":{"name":"测试","assets":[{"name":"main","type":"icon","uri":"embeded://media-marker"}],
          "extensions":{"opaque":{"my_api_key":"secret-marker","headers":{"Authorization":"secret-marker"},"other":"kept"},
          "tavern_helper":{"scripts":[{"id":"a","name":"测试脚本","content":"inert-marker",
           "data":{"value":"private-marker","access_token":"secret-marker"},"enabled":true}],"other":"private-marker"}}}}
        """#.utf8)
        let card = try await archive.importCard(raw)
        var fields = card.fields
        fields.helperScriptsAllowed = true
        fields.mutedScriptIDs = ["a"]
        let safe = try await archive.exportEditedCard(fields)
        let extended = try await archive.exportEditedCard(fields, includingHelperData: true)
        let basic = try await archive.exportEditedCard(fields, preservingOriginal: false, includingHelperData: true)
        #expect(safe.removedCredentialFields && !safe.includesHelperData && extended.includesHelperData)
        #expect(!basic.usedOriginal && !basic.includesHelperData)
        for result in [safe, extended, basic] {
            let text = String(decoding: result.data, as: UTF8.self)
            #expect(!text.contains("secret-marker") && !text.contains("media-marker"))
            #expect(!text.contains("helperScriptsAllowed") && !text.contains("mutedScriptIDs"))
            #expect(text.contains("private-marker") == result.includesHelperData)
            #expect(text.contains("kept") == result.usedOriginal)
            let reread = try StoryTavernCardParser.parse(data: result.data)
            #expect(reread.helperScripts.map(\.content) == (result.includesHelperData ? ["inert-marker"] : []))
            #expect(reread.fields.enabledHelperScripts.isEmpty)
        }
        let id = try #require(card.sourceID)
        #expect(try await archive.original(id: id) == raw)
    }

    @Test func handwrittenAndLegacyCardsExportWithoutChangingTheCatalog() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        var fields = StoryCastMember(name: "手写人", description: "手写设定").card
        fields.firstMessage = "一"
        fields.alternateGreetings = ["二"]
        fields.groupOnlyGreetings = ["三"]
        fields.nickname = "小名"
        fields.depthPrompt = .init(prompt: "深度", depth: 6, role: "assistant")
        fields.regexRules = [.init(name: "替换", pattern: "a", replacement: "b", enabled: false,
                                   stages: [.display], placement: [2], minDepth: 0, runOnEdit: false, scriptID: "fixture")]
        let manual = try await archive.exportEditedCard(fields)
        #expect(manual.version == "V3" && !manual.usedOriginal)
        let card = try StoryTavernCardParser.parse(data: manual.data)
        #expect(card.name == fields.name && card.nickname == fields.nickname && card.description == fields.description)
        #expect(card.alternateGreetings == ["二"] && card.groupOnlyGreetings == ["三"])
        #expect(card.regexRules == fields.regexRules && card.depthPrompt == fields.depthPrompt)
        #expect(try await archive.summaries().isEmpty)
        let old = Data(#"{"char_name":"甲","char_persona":"旧","char_greeting":"初","world_scenario":"原场","extra":8}"#.utf8)
        var legacy = try await archive.importCard(old).fields
        legacy.name = "乙"
        legacy.description = "新"
        legacy.firstMessage = "再遇"
        let exported = try await archive.exportEditedCard(legacy)
        let root = try object(exported.data)
        let body = try #require(root["data"] as? Object)
        #expect(root["spec"] as? String == "chara_card_v3" && root["spec_version"] as? String == "3.0")
        #expect(body["char_name"] as? String == "乙" && body["char_persona"] as? String == "新")
        #expect(body["char_greeting"] as? String == "再遇" && body["extra"] as? Int == 8)
        #expect(body["scenario"] as? String == "原场" && body["world_scenario"] as? String == "原场")
        let local = try await archive.saveCharacter(StoryCastMember(name: "本机人物").card)
        let detached = try await archive.exportEditedCard(local.fields)
        #expect(!String(decoding: detached.data, as: UTF8.self).contains("yuejing_card_id"))
    }

    @Test func carrierSelectionReusesPngV3AndCharxMetadata() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let archive = StoryCharacterCardArchive(root: f.root.appendingPathComponent("cards"))
        // Synthetic 1x1 PNG with a conflicting flat chara followed by compressed iTXt ccv3.
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAALnRFWHRjaGFyYQBleUp1WVcxbElqb2labXhoZENJc0lteGxaMkZqZVNJNmRISjFaWDA9NRSPnQAAAHxpVFh0Y2N2MwABAGVuAE5hbWUAeJxLrfSqSnYPy/LMys+MNMrISM51S4s0cquMcrM08q30LPbM8yuPCvdLS8kNq0w2yilLyvQ088zyLfV1BsrlBmWkuLtm+ucVZyblupVEBQPlck1zUkD6ci3LIyPcDEFifi4plmmBtrYAKYklatuvflMAAAAKSURBVHicY2AAAAACAAFIr6RxAAAAAElFTkSuQmCC"))
        let file = f.root.appendingPathComponent("sample.charx")
        let json = Data(#"{"spec":"chara_card_v3","data":{"name":"new","opaque":47}}"#.utf8)
        try EPUBTestSupport.writeZIP(at: file, entries: [
            ("card.json", json, .deflate), ("assets/opaque.bin", Data("media-marker".utf8), .none)
        ])
        for original in [png, try Data(contentsOf: file)] {
            let source = try await archive.importCard(original)
            #expect(source.name == "new")
            var fields = source.fields
            fields.name = "新版"
            let output = try await archive.exportEditedCard(fields)
            let root = try object(output.data)
            let body = try #require(root["data"] as? Object)
            #expect(body["opaque"] as? Int == 47 && body["legacy"] == nil)
            #expect(try StoryTavernCardParser.parse(data: output.data).name == "新版")
            #expect(!String(decoding: output.data, as: UTF8.self).contains("media-marker"))
            let id = try #require(source.sourceID)
            #expect(try await archive.original(id: id) == original)
        }
    }

    @Test func unavailableOriginalAndDivergentRulesRequireDeliberateFallback() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let folder = f.root.appendingPathComponent("cards")
        let archive = StoryCharacterCardArchive(root: folder)
        let card = try await archive.importCard(Data(#"{"name":"旧卡","extra":"never-guess"}"#.utf8))
        let id = try #require(card.sourceID)
        var divergent = card.fields
        divergent.regexRules = [.init(name: "新增", pattern: "a", replacement: "b", enabled: false,
                                      stages: [.source], placement: [2])]
        await #expect(throws: StoryCharacterCardExportError.incompatibleRules) {
            try await archive.exportEditedCard(divergent)
        }
        try Data(#"{"name":"误放"}"#.utf8).write(to: folder.appendingPathComponent(id + ".source"))
        await #expect(throws: StoryCharacterCardExportError.sourceUnavailable) {
            try await archive.exportEditedCard(card.fields)
        }
        try await archive.remove(id: id)
        await #expect(throws: StoryCharacterCardExportError.sourceUnavailable) {
            try await archive.exportEditedCard(card.fields)
        }
        let fallback = try await archive.exportEditedCard(divergent, preservingOriginal: false)
        let reread = try StoryTavernCardParser.parse(data: fallback.data)
        #expect(reread.name == "旧卡" && reread.regexRules == divergent.regexRules)
        #expect(!String(decoding: fallback.data, as: UTF8.self).contains("never-guess"))
        await #expect(throws: StoryCharacterCardExportError.invalidName) {
            try await archive.exportEditedCard(StoryCastMember(name: "  ").card)
        }
    }
}
