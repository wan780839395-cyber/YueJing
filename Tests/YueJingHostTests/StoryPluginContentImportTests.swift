import Foundation
import ReaderDomain
import Testing
import WebKit
@testable import YueJing

/// The transport is deliberately disabled. The bytes and both destinations
/// are local fixtures, isolated from the user's card catalog and branches.
struct StoryPluginContentImportTests {
    private typealias Import = StoryPluginContentImport

    @MainActor
    @Test func builtinCopiesSurviveReuseAndRecoverAfterClearing() async throws {
        let retry = await StoryTavernBuiltins.shouldReloadOnOpen(
            startupErrors: [StoryTavernBuiltins.startupIssue: StoryTavernBuiltins.unavailable]
        )
        try #require(retry)
        let unrelated = await StoryTavernBuiltins.shouldReloadOnOpen(startupErrors: ["sample": "fixture"])
        let healthy = await StoryTavernBuiltins.shouldReloadOnOpen(startupErrors: [:])
        #expect(!unrelated && !healthy)

        let controller = WKUserContentController()
        let common = StoryTavernBuiltins.resources
        let panel = common + [StoryTavernBuiltins.tokenizerResource, StoryTavernBuiltins.classicResource]
        @MainActor
        func requireScripts(_ names: [String], afterForeign: Bool = false) throws {
            let scripts = controller.userScripts
            let expected = (afterForeign ? ["/* unrelated */"] : []) + names.map { "// YueJing built-in " + $0 }
            let headers = scripts.map { String($0.source.prefix(while: { $0 != "\n" })) }
            try #require(headers == expected)
            let atStart = scripts.allSatisfy { $0.isForMainFrameOnly && $0.injectionTime == .atDocumentStart }
            #expect(atStart)
        }
        let inline = StoryTavernBuiltins.install(into: controller, inline: true)
        try #require(inline)
        try requireScripts(common)
        let original = try #require(controller.userScripts.first)
        // Simulate WebKit returning copies, even on a runtime that normally
        // preserves the original Objective-C wrapper.
        let copy = WKUserScript(source: original.source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        #expect(original !== copy)
        controller.removeAllUserScripts()
        controller.addUserScript(copy)
        let upgraded = StoryTavernBuiltins.install(into: controller)
        try #require(upgraded)
        try requireScripts(panel)
        let repeated = StoryTavernBuiltins.install(into: controller)
        try #require(repeated)
        try requireScripts(panel)
        controller.removeAllUserScripts()
        let foreign = WKUserScript(source: "/* unrelated */", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        controller.addUserScript(foreign)
        let reinstalled = StoryTavernBuiltins.install(into: controller, inline: true)
        try #require(reinstalled)
        try requireScripts(common, afterForeign: true)
        #expect(controller.userScripts.first?.source == foreign.source)
    }

    @MainActor
    @Test func modelApprovalTracksSpeakerAndPersonaWithinOneSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LibraryStore(root: folder)
        let service = LibraryService(store: store)
        var cast = StoryCast(playerName: "Player", characterName: "Speaker", isPureTavern: true)
        cast.add(StoryCastMember(name: "Guest"))
        cast.personas.append(StoryPersona(name: "Visitor"))
        let first = try await service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                 premise: "", profile: cast.applying(to: .init()), title: "Scene")
        let approved = StoryHostModelApproval.Participant(first)
        var changed = first
        cast.speakerID = cast.members[1].id
        changed.profile = cast.applying(to: .init())
        #expect(first.id == changed.id && first.speakerID != changed.speakerID)
        #expect(StoryHostModelApproval.Participant(changed) != approved)
        cast.speakerID = cast.members[0].id
        cast.personaID = cast.personas[1].id
        changed.profile = cast.applying(to: .init())
        #expect(first.id == changed.id && first.speakerID == changed.speakerID)
        #expect(StoryHostModelApproval.Participant(changed) != approved)
        cast.personaID = cast.personas[0].id
        changed.profile = cast.applying(to: .init())
        #expect(StoryHostModelApproval.Participant(changed) == approved)

        var task = StoryPresetScheduledTask(id: "current", name: "Template", commands: "", interval: 1,
            floorType: "all", triggerTiming: "chat_changed", disabled: false, buttonActivated: true,
            autoEnabled: false, extractRegex: "", scaffold: [.init(role: "user", text: "fixture")],
            assignedProfileID: UUID())
        task.requiresModelBinding = true
        #expect(StoryHostModelApproval.templateStillAllowed(task, current: task, automatic: false, masterEnabled: false))
        #expect(!StoryHostModelApproval.templateStillAllowed(task, current: task, automatic: true, masterEnabled: true))
        task.automaticModelCallsAllowed = true
        #expect(StoryHostModelApproval.templateStillAllowed(task, current: task, automatic: true, masterEnabled: true))
        #expect(!StoryHostModelApproval.templateStillAllowed(task, current: task, automatic: true, masterEnabled: false))
        #expect(!StoryHostModelApproval.templateStillAllowed(task, current: nil, automatic: false, masterEnabled: true))
        var edited = task
        edited.disabled = true
        #expect(!StoryHostModelApproval.templateStillAllowed(task, current: edited, automatic: false, masterEnabled: true))
        edited = task
        edited.assignedProfileID = UUID()
        #expect(!StoryHostModelApproval.templateStillAllowed(task, current: edited, automatic: true, masterEnabled: true))
    }

    @Test func externalImportRequiresDirectBoundAddress() async throws {
        let id = UUID()
        let address = "https://files.invalid/path/card.json?version=2"
        let request = ["type": "importFromExternalUrl", "session": id.uuidString, "url": address]
        let source = try Import(request, sessionID: id)
        #expect(source.downloadNotice.message.contains(address))
        #expect(source.downloadNotice.message.contains("不会自动附带") && source.downloadNotice.message.contains("写入网址"))
        #expect(source.target.absoluteString == address)
        for url in ["http://files.invalid/card.json", "file:///tmp/test", "data:text/plain,blocked",
                    "https://files.invalid/", "https://user:pass@files.invalid/card.json",
                    "https://files.invalid/card.json#fragment", UUID().uuidString] {
            var altered = request
            altered["url"] = url
            #expect(throws: Import.Failure.self) { try Import(altered, sessionID: id) }
        }
        for (key, value) in [("preserveFileName", "../card.json"), ("session", UUID().uuidString),
                             ("approved", "true"), ("type", "installExtension")] {
            var altered = request
            altered[key] = value
            #expect(throws: Import.Failure.self) { try Import(altered, sessionID: id) }
        }
        do {
            _ = try await source.load { false }
            Issue.record("A denied connection must not reach the download step")
        } catch Import.Failure.offline {}
        for text in ["{}", #"{"name":"plugin","commands":"not a card"}"#, #"{"entries":[]}"#, "not JSON"] {
            #expect(throws: Import.Failure.self) { try source.preview(Data(text.utf8)) }
        }
        let restricted = #"{"entries":[{"content":"private","extensions":{"yuejing_world_info_v1":{"privateOrigin":true}}}]}"#
        do {
            _ = try source.preview(Data(restricted.utf8))
            Issue.record("Identity-bound entries must use the local owner picker")
        } catch Import.Failure.identity {}
    }

    @Test func externalContentPreviewUsesBranchAndArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root.appendingPathComponent("Library", isDirectory: true))
        let service = LibraryService(store: store)
        let archive = StoryCharacterCardArchive(root: root.appendingPathComponent("Cards", isDirectory: true))
        let cast = StoryCast(playerName: "Player", characterName: "Speaker", isPureTavern: true)
        let first = try await service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                 premise: "", profile: cast.applying(to: .init()), title: "First")
        let other = try await service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                 premise: "", profile: cast.applying(to: .init()), title: "Other")
        let source = try Import(["type": "importFromExternalUrl", "session": first.id.uuidString,
                                 "url": "https://files.invalid/file.json", "preserveFileName": "Weather.json"],
                                sessionID: first.id)
        let bytes = Data(#"{"spec":"chara_card_v2","data":{"name":"Visitor","description":"Card text"}}"#.utf8)
        let card = try source.preview(bytes)
        let book = try source.preview(Data(#"{"entries":[{"content":"sunny"},{"content":"rain","disable":true}]}"#.utf8))
        #expect(card.notice.message.contains("Visitor") && card.notice.message.contains("Card text"))
        #expect(book.notice.message.contains("Weather") && book.notice.message.contains("rain"))
        #expect(try await archive.summaries().isEmpty)
        #expect(try await store.storyWorldBookEntries(sessionID: first.id).isEmpty)
        let cardKind = try await card.save(in: store, archive: archive)
        let copies = try await archive.summaries()
        let saved = try #require(copies.first)
        #expect(cardKind == "character" && copies.count == 1 && saved.name == "Visitor")
        #expect(try await archive.original(id: saved.id) == bytes)
        let bookKind = try await book.save(in: store, archive: archive)
        let rows = try await store.storyWorldBookEntries(sessionID: first.id)
        #expect(bookKind == "lorebook" && rows.count == 2)
        #expect(rows.allSatisfy { $0.sessionID == first.id.uuidString && $0.groupName == "Weather" })
        #expect(rows.contains { $0.content == "rain" && !$0.enabled })
        #expect(try await store.storyWorldBookEntries(sessionID: other.id).isEmpty)
        #expect(try await store.storyWorldBookEntries().isEmpty)

        let original = try await store.saveStoryDocument("earlier", title: "Notes", mode: .off, scope: .chat, for: first)
        let text = "First line 🦊\r\n{{verbatim}} and <script>literal</script>"
        let request = ["type": "saveDataBankText", "session": first.id.uuidString, "name": "Notes.md", "text": text]
        let addition = try Import.Document(request, session: first)
        #expect(addition.notice.message.contains(text))
        #expect(throws: StoryDataBankError.self) { try Import.Document(request, session: other) }
        for (key, value) in [("scope", "global"), ("replacing", original.id.uuidString), ("text", "\0"),
                             ("name", "folder/file.md"), ("title", "other")] {
            var altered = request
            altered[key] = value
            #expect(throws: StoryDataBankError.self) { try Import.Document(altered, session: first) }
        }
        let before = try await store.storyDataBank(for: first)
        #expect(before.items == [original])
        let inserted = try await addition.save(in: store)
        let after = try await store.storyDataBank(for: first)
        #expect(after.items.count == 2 && after.items.contains(original) && after.items.contains(inserted))
        #expect(inserted.title == "Notes" && inserted.mode == .related && inserted.scope == .chat)
        #expect(try await store.storyDocumentText(inserted, for: first) == text)
        #expect(try await store.storyDocumentText(original, for: first) == "earlier")
        #expect(try await store.storyDataBank(for: other).items.isEmpty)
        let result = try await store.storyDocumentMatches(for: first, query: "verbatim")
        #expect(result.excerpts.contains { $0.item == inserted && $0.text == text })
    }
}
