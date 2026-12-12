import Foundation
import Testing
@testable import ReaderDomain

struct StoryQuickReplySetTests {
    typealias List = StoryQuickReplySetConfiguration
    typealias Action = StoryQuickAction

    private func library() throws -> [Action] {
        let source = Data(#"""
        [{"name":"铸铺","qrList":[{"label":"问路","message":"/return 石桥","executeOnAi":true}]},
         {"name":"客栈","qrList":[{"label":"问路","message":"/return 石阶","executeOnAi":true}]},
         {"name":"行囊","qrList":[{"label":"翻找","message":"/run 问路 | /setinput {{pipe}}"}]},
         {"name":"旧版","qrList":[{"label":"旧按钮","message":"/return 山崖","executeBeforeGeneration":true}]}]
        """#.utf8)
        var buttons = try Action.importSillyTavernQuickRepliesJSON(source)
        for index in buttons.indices { buttons[index].offersEventPreviews = true }
        return buttons
    }

    @Test func orderedScopesDeduplicateEventsKeepHiddenSetsAndAllowQualifiedCalls() throws {
        let original = try library()
        var links = List([.init("客栈", visible: false), .init("客栈"), .init("行囊")])
        #expect(links.setList.count == 2)
        links.move("行囊", by: -1)
        let view = StoryQuickReplyBindings(global: links, chat: .init([.init("铸铺")]),
            character: .init([.init("行囊")])).resolving(original)
        #expect(view.compactMap { $0.quickReply?.setName } == ["行囊", "客栈", "铸铺", "旧版"])
        #expect(view.map(\.isVisible) == [true, false, true, false])
        #expect(view[1].isActive && !view[3].isActive && !view[3].participatesInGeneration)
        #expect(view[0].activeSetScopes == [.global, .character])
        let encoded = try JSONEncoder().encode(view)
        let roundTrip = try JSONDecoder().decode([Action].self, from: encoded)
        #expect(roundTrip.allSatisfy { $0.activeSetScopes == nil })
        let allActive = StoryQuickReplyBindings().resolving(original).allSatisfy(\.isActive)
        #expect(allActive)
        #expect(StoryQuickReplyBindings(global: .init()).resolving(original).allSatisfy { !$0.isActive })
    }

    @Test func duplicateBlankSlotsKeepTheirPositionsAcrossReimport() throws {
        let source = Data(#"{"name":"页","qrList":[{"message":""},{"message":""},{"message":"三"}]}"#.utf8)
        let first = try Action.importSillyTavernQuickRepliesJSON(source)
        let installed = Action.mergingQuickReplies(first, into: [])
        #expect(installed.map(\.id) == first.map(\.id))
        let second = try Action.importSillyTavernQuickRepliesJSON(source)
        #expect(Action.mergingQuickReplies(second, into: installed) == first)
        let archive = try Action.exportQuickReplySet("页", from: installed, as: "页")
        let imported = try Action.importSillyTavernQuickRepliesJSON(archive.data)
        #expect(imported.compactMap { $0.quickReply?.message } == ["", "", "三"])
    }

    @Test func legacySlotsAndWrappedPresetsMigrateIntoV2WithoutGrantingExecution() throws {
        let input = Data(#"""
        {"quickReplyPresets":[{"name":"旧集","quickActionEnabled":true,"AutoInputInject":true,
          "placeBeforeInputEnabled":true,"quickReplySlots":[{"label":"等候","hidden":true,"mes":"/echo 读",
          "autoExecute_chatLoad":true,"autoExecute_beforeGeneration":true,"automationId":"a"}]}]}
        """#.utf8)
        let library = try Action.importSillyTavernQuickRepliesJSON(input)
        let action = try #require(library.first)
        let definition = try #require(action.quickReply)
        #expect(definition.beforeGeneration && definition.injectInput && definition.placeBeforeInput && definition.disableSend)
        #expect(!action.isVisible && action.offersEventPreviews != true && !action.participatesInGeneration)
        #expect(definition.events == [.changed, .beforeGeneration] && definition.automationID == "a")
        let exported = try Action.exportQuickReplySet("旧集", from: library, as: "新集")
        let root = try StoryChatJSONL.object(exported.data)
        #expect(root["version"] as? Int == 2 && root["name"] as? String == "新集")
        #expect(root["quickReplySlots"] == nil && exported.repairedIDs == 0)
        let back = try #require(try Action.importSillyTavernQuickRepliesJSON(exported.data).first?.quickReply)
        #expect(back.message == "/echo 读" && back.hidden && back.beforeGeneration)
    }

    @Test func exportKeepsSetFlagsAndOriginalIDsButNeverLocalGrantsOrOtherSets() throws {
        let source = Data(#"""
        [{"version":2,"name":"灯","color":"red","idIndex":18,"onlyBorderColor":true,"apiKey":"omit",
        "future":{"owned":9,"authorization":"omit"},"qrList":[
          {"id":3,"label":"敲门","message":"/echo A","isHidden":true,"executeOnUser":true,
           "autoApplyLocalVariables":true,"contextList":[{"set":"树","isChained":true}],"futureBtn":1},
          {"id":3,"label":"回头","message":"B"},{"id":1,"message":"留下"}]},
         {"name":"别组","qrList":[{"label":"离开","message":"不导出"}]}]
        """#.utf8)
        var selected = try Action.importSillyTavernQuickRepliesJSON(source)
        selected[0].autoApplyLocalVariables = true
        selected[0].offersEventPreviews = true
        selected[0].showInComposer = true
        let standard = try Action.exportQuickReplySet("灯", from: selected, as: "灯")
        let root = try StoryChatJSONL.object(standard.data)
        let rows = try #require(root["qrList"] as? [[String: Any]])
        #expect(rows.compactMap { $0["id"] as? Int } == [3, 2, 1])
        #expect(root["idIndex"] as? Int == 18 && root["color"] as? String == "red")
        #expect(root["future"] == nil && rows[0]["futureBtn"] == nil && rows[0]["contextList"] != nil)
        #expect(standard.automatic == 1 && standard.repairedIDs == 1 && !standard.mixedSettings)
        let extended = try Action.exportQuickReplySet("灯", from: selected, as: "灯", includingExtensions: true)
        let text = String(decoding: extended.data, as: UTF8.self)
        #expect(text.contains("futureBtn") && text.contains("owned"))
        #expect(!text.contains("omit") && !text.contains("autoApplyLocal") && !text.contains("不导出"))
        let restored = try Action.importSillyTavernQuickRepliesJSON(extended.data)
        #expect(restored[0].offersEventPreviews == nil && restored[0].autoApplyLocalVariables == nil && !restored[0].isVisible)
    }

    @MainActor
    @Test func chatAndMemberLinksCopyOnForkAndNeverActivateFromAnImportedHeader() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"访客","character_name":"乙","chat_metadata":{"quickReply":{"extra":4,"setList":[{"set":"客栈","isVisible":false,"rank":9}]}}}
        {"name":"访客","is_user":true,"mes":"敲门"}
        {"name":"乙","is_user":false,"mes":"夜深了"}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "门")
        defer { StoryQuickReplySetStore.clear(sessionID: room.id) }
        let proposed = try #require(try await f.store.storyTavernMetadata(sessionID: room.id).proposedQuickReplySets)
        #expect(proposed == List([.init("客栈", visible: false)]))
        #expect(StoryQuickReplySetStore.load(for: room).chat == nil)
        var chosen = proposed
        chosen.set("行囊", active: true)
        chosen.move("行囊", by: -1)
        try StoryQuickReplySetStore.save(chosen, scope: .chat, session: room)
        let member = List([.init("铸铺")])
        try StoryQuickReplySetStore.save(member, scope: .character, session: room)
        let child = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 1)
        defer { StoryQuickReplySetStore.clear(sessionID: child.id) }
        #expect(StoryQuickReplySetStore.load(for: child).chat == chosen)
        #expect(StoryQuickReplySetStore.load(for: child).character == member)
        try StoryQuickReplySetStore.save(.init(), scope: .chat, session: child)
        try StoryQuickReplySetStore.save(nil, scope: .character, session: child)
        #expect(StoryQuickReplySetStore.load(for: room).chat == chosen)
        #expect(StoryQuickReplySetStore.load(for: room).character == member)
        let data = try await f.store.exportStoryChat(sessionID: room.id)
        let exported = try StoryChatJSONL.inspect(data)
        let header = try StoryChatJSONL.object(exported.header)
        let metadata = try #require(header["chat_metadata"] as? [String: Any])
        let config = try #require(metadata["quickReply"] as? [String: Any])
        let names = try #require(config["setList"] as? [[String: Any]])
        #expect(names.compactMap { $0["set"] as? String } == ["行囊", "客栈"])
        #expect(config["extra"] as? Int == 4 && names[1]["rank"] as? Int == 9)
        let simple = try await f.store.exportStoryChat(sessionID: room.id, mode: .visibleDialogue)
        #expect(!String(decoding: simple, as: UTF8.self).contains("quickReply"))
        try await f.store.deleteStorySession(id: child.id)
        #expect(StoryQuickReplySetStore.load(for: child).chat == nil)
    }

    @MainActor
    @Test func identicalCardSourcesShareOnlyTheirOwnLinksAndCustomMembersUseIDs() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let suite = "qr-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var cast = StoryCast(playerName: "甲", characterName: "青")
        let original = try #require(cast.speakerID)
        cast.members[0].card.sourceID = "source-a"
        var other = StoryCastMember(name: "青")
        other.card.sourceID = "source-b"
        let guest = StoryCastMember(name: "青")
        cast.add(other)
        cast.add(guest)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "甲", premise: "",
                                                  profile: cast.applying(to: .init()), title: "客栈")
        let first = try #require(room.selectingGroupMember(original))
        let second = try #require(room.selectingGroupMember(other.id))
        let third = try #require(room.selectingGroupMember(guest.id))
        let secondRoom = try await f.service.startStory(book: nil, roleKind: .original, roleName: "甲", premise: "",
                                                        profile: cast.applying(to: .init()), title: "渡口")
        let linked = List([.init("铸铺")])
        try StoryQuickReplySetStore.save(linked, scope: .character, session: first, defaults: defaults)
        try StoryQuickReplySetStore.save(List([.init("客栈")]), scope: .character, session: third, defaults: defaults)
        #expect(StoryQuickReplySetStore.load(for: first, defaults: defaults).character == linked)
        #expect(StoryQuickReplySetStore.load(for: second, defaults: defaults).character == nil)
        let reopened = try #require(secondRoom.selectingGroupMember(original))
        #expect(StoryQuickReplySetStore.load(for: reopened, defaults: defaults).character == linked)
        let anotherGuest = try #require(secondRoom.selectingGroupMember(guest.id))
        #expect(StoryQuickReplySetStore.load(for: anotherGuest, defaults: defaults).character == nil)
    }

    @Test func eventKeepsTheActualSpeakersMacroAndHearingButCommitsAgainstTheSavedCast() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "小满", characterName: "灯匠")
        let guest = StoryCastMember(name: "书童")
        cast.add(guest)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "小满", premise: "",
                                                  profile: cast.applying(to: .init()), title: "客栈")
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "mock")
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "轻敲",
                                                                configuration: config)
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "原话不可见" }
        let selected = try #require(room.selectingGroupMember(guest.id))
        var plan = try await f.service.storyHearingPlan(for: room)
        let line = try #require(plan.lines.first { !$0.isUser })
        plan.setHearing(.report("有人来访"), for: guest.id, at: line)
        let saved = try await f.service.saveStoryHearing(plan)
        let raw = Data(#"{"name":"甲","qrList":[{"label":"记录","executeOnAi":true,"message":"/setvar key=seen {{char}}-{{lastMessage}}"}]}"#.utf8)
        var entries = try Action.importSillyTavernQuickRepliesJSON(raw)
        entries[0].offersEventPreviews = true
        let options = StoryQuickReplyBindings(global: .init(), character: .init([.init("甲")])).resolving(entries)
        let preview = try await f.service.previewQuickReply(options[0], session: room, turns: saved, input: "",
                                                           event: .assistant, library: options, actingAs: selected)
        let text = try #require(preview.plan.updates["seen"])
        #expect(text.contains("书童") && text.contains("有人来访") && !text.contains("原话不可见"))
        _ = try await f.service.applyQuickReply(preview)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values["seen"] == text)
    }

    @MainActor
    @Test func browserReceivesOnlyTheReviewedActiveVersionWithStableLabelAndIndexGaps() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let suite = "qr-share-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = Data(#"""
        [{"name":"甲","qrList":[{"label":"去哪","message":"PRIVATE"}]},
         {"name":"乙","qrList":[{"label":"去哪","message":"可见","id":9,"isHidden":true,"extra":"NOT_SHARED"},
                                {"label":"下一项","message":"/return b","id":9}]},
         {"name":"丙","qrList":[{"label":"角色按钮","message":"c"}]},
         {"name":"丁","qrList":[{"label":"闲置","message":"HIDDEN"}]}]
        """#.utf8)
        let all = try Action.importSillyTavernQuickRepliesJSON(input)
        let cast = StoryCast(playerName: "夜", characterName: "云", isPureTavern: true)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "夜", premise: "",
            profile: cast.applying(to: .init()), title: "灯下")
        try StoryQuickReplySetStore.save(List([.init("甲"), .init("乙")]), scope: .global, session: room, defaults: defaults)
        try StoryQuickReplySetStore.save(List([.init("乙")]), scope: .chat, session: room, defaults: defaults)
        try StoryQuickReplySetStore.save(List([.init("丙")]), scope: .character, session: room, defaults: defaults)
        #expect(try StoryQuickReplySharing.catalog(for: room, library: all, defaults: defaults) == Data("[]".utf8))
        for name in ["乙", "丙", "丁"] {
            try StoryQuickReplySharing.set(name, enabled: true, sessionID: room.id, reviewed: all, current: all, defaults: defaults)
        }
        let data = try StoryQuickReplySharing.catalog(for: room, library: all, defaults: defaults)
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let text = String(decoding: data, as: UTF8.self)
        #expect(rows.count == 3 && rows.compactMap { $0["index"] as? Int } == [1, 2])
        #expect(rows[0]["preferred"] as? Bool == false && rows[0]["isHidden"] as? Bool == true)
        #expect(rows[0]["scopes"] as? [String] == ["global", "chat"])
        #expect(rows[0]["id"] as? Int == 9 && rows[1]["id"] as? Int == 1)
        #expect(rows[2]["index"] == nil && rows[2]["set"] as? String == "丙")
        #expect(!text.contains("PRIVATE") && !text.contains("NOT_SHARED") && !text.contains("HIDDEN"))
        let child = UUID()
        StoryQuickReplySetStore.clone(from: room.id, to: child, defaults: defaults)
        #expect(StoryQuickReplySharing.shared(all, sessionID: child, defaults: defaults).isEmpty)
        StoryQuickReplySetStore.clear(sessionID: room.id, defaults: defaults)
        #expect(StoryQuickReplySharing.shared(all, sessionID: room.id, defaults: defaults).isEmpty)
    }

    @MainActor
    @Test func sharingGrantsRequireTheSameReviewedActionsAndNeverFollowAnEqualNamedReplacement() throws {
        let suite = "qr-approval-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = try library(), replaced = try library(), id = UUID()
        try StoryQuickReplySharing.set("客栈", enabled: true, sessionID: id, reviewed: original, current: original, defaults: defaults)
        #expect(StoryQuickReplySharing.shared(original, sessionID: id, defaults: defaults) == ["客栈"])
        #expect(StoryQuickReplySharing.shared(replaced, sessionID: id, defaults: defaults).isEmpty)
        #expect(throws: StoryTurnError.self) {
            try StoryQuickReplySharing.set("客栈", enabled: true, sessionID: id, reviewed: original, current: replaced, defaults: defaults)
        }
        var changed = original
        changed[1].quickReply?.setAttributes = Data(#"{"new":true}"#.utf8)
        #expect(StoryQuickReplySharing.shared(changed, sessionID: id, defaults: defaults).isEmpty)
        try StoryQuickReplySharing.set("客栈", enabled: false, sessionID: id, reviewed: [], current: [], defaults: defaults)
        #expect(StoryQuickReplySharing.shared(original, sessionID: id, defaults: defaults).isEmpty)
    }
}
