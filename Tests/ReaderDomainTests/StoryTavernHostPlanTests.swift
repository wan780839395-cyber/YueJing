import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernHostPlanTests {
    @Test func previewGrantCannotBeBorrowedByAnotherRequestPageOrGenerationType() {
        let first = UUID(), next = UUID()
        var gate = StoryVirtualGenerationEligibility()
        func claim(_ id: UUID, _ type: StoryGenerationType = .normal, page: String = "first") -> Bool {
            gate.claim(id, generation: type, page: page)
        }
        gate.begin(first)
        #expect(!claim(first))
        gate.bind(first, generation: .normal, page: "first")
        #expect(!claim(next))
        #expect(!claim(first, .quiet))
        #expect(!claim(first, .impersonate))
        #expect(!claim(first, page: "replacement"))
        gate.invalidate(first)
        #expect(!claim(first))
        gate.begin(next)
        gate.bind(first, generation: .normal, page: "first")
        gate.invalidate(first)
        #expect(gate.preparing(next))
        gate.bind(next, generation: .swipe, page: "replacement")
        #expect(claim(next, .swipe, page: "replacement"))
        #expect(!claim(next, .swipe, page: "replacement"))
        gate.finishRound(first, awaitingTool: true)
        #expect(!claim(next, .swipe, page: "replacement"))
        gate.finishRound(next, awaitingTool: true)
        #expect(claim(next, .swipe, page: "replacement"))
        gate.finishRound(next, awaitingTool: false)
        #expect(!claim(next, .swipe, page: "replacement"))
        gate.begin(first)
        gate.bind(first, generation: .normal, page: "first")
        #expect(claim(first))
        gate.discardDocument()
        gate.finishRound(first, awaitingTool: true)
        #expect(!claim(first))
    }

    @Test func virtualBridgeCarriesThePreviewIDIntoTheActualTurnExecutor() async throws {
        let bridge = StoryVirtualGenerationBridge()
        let preview = UUID(), sessionID = UUID()
        let url = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let configuration = StoryModelConfiguration(endpoint: url, model: "fixture")
        bridge.registerTurnExecutor { id, session, _, _, generation, names, approval, partial in
            guard id == preview, session == sessionID, generation == .regenerate,
                  names == ["tool"], approval else { return nil }
            await partial("preview")
            return StoryVirtualGenerationResult(text: "confirmed")
        }
        let irrelevant = try await bridge.executeIfRegistered(
            requestID: UUID(), sessionID: sessionID, configuration: configuration, body: Data(),
            generationType: .regenerate, nativeToolNames: ["tool"], requireDirectApproval: true
        ) { _ in }
        #expect(irrelevant == nil)
        let accepted = try await bridge.executeIfRegistered(
            requestID: preview, sessionID: sessionID, configuration: configuration, body: Data(),
            generationType: .regenerate, nativeToolNames: ["tool"], requireDirectApproval: true
        ) { _ in }
        #expect(accepted?.text == "confirmed")
    }

    @Test func streamingCursorEmitsCompleteDeltasAndRejectsLatePreviews() throws {
        var parser = StoryModelSSEParser(format: .stream)
        var cursor = StoryVirtualOutputStream()
        let chunks = ["e", "\u{301}", "🎭"]
        var deltas: [String] = []
        for chunk in chunks {
            let event = "data: {\"choices\":[{\"delta\":{\"content\":\"\(chunk)\"}}]}\n\n"
            for byte in event.utf8 {
                if try parser.feed(byte), let delta = cursor.append(parser) { deltas.append(delta) }
            }
            let repeatRead = cursor.append(parser)
            #expect(repeatRead == nil)
        }
        #expect(deltas == chunks)
        #expect(cursor.sequence == 3 && cursor.received == 0)
        let acceptance = [0, 2, 2, 1, 4, 3].map { cursor.acceptsPreview($0) }
        #expect(acceptance == [false, true, false, false, false, true])
        #expect(cursor.received == 3)
        var another = StoryVirtualOutputStream()
        let old = another.acceptsPreview(3)
        #expect(!old)
    }

    @Test func gzipFallbackOnlyInflatesAnEnabledHelpersEmbeddedMember() throws {
        // Synthetic gzip members for "Synthetic gzip" and 70,000 ASCII e bytes.
        let literal = "H4sIAAAAAAAACguuzCvJSC3JTFZIr8osAACnuNSODgAAAA=="
        let repeated = "H4sIAAAAAAAACu3BMQEAAADCoLTrX8ESnkABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAG8Ds+2s6HARAQA="
        var task = StoryPresetScheduledTask(
            id: "synthetic", name: "fixture", commands: "<<taskjs>> DecompressionStream('gzip') '\(literal)' <</taskjs>>",
            interval: 1, floorType: "all", triggerTiming: "chat_changed", disabled: false,
            buttonActivated: false, autoEnabled: true, extractRegex: "", scaffold: []
        )
        #expect(StoryTavernHelperGzip.unpack(literal, in: task) == nil)
        task.helperScriptJSON = #"{"id":"synthetic","enabled":true}"#
        #expect(StoryTavernHelperGzip.unpack(literal, in: task) == Data("Synthetic gzip".utf8))
        #expect(StoryTavernHelperGzip.unpack(repeated, in: task) == nil)
        task.disabled = true
        #expect(StoryTavernHelperGzip.unpack(literal, in: task) == nil)
        task.disabled = false
        task.commands += repeated
        let expanded = try #require(StoryTavernHelperGzip.unpack(repeated, in: task))
        #expect(expanded == Data(repeating: 101, count: 70_000))
        var bytes = try #require(Data(base64Encoded: literal))
        let extra = (bytes + Data([0])).base64EncodedString()
        bytes[bytes.count - 8] ^= 1
        let broken = bytes.base64EncodedString()
        task.commands += " \(extra) \(broken)"
        #expect(StoryTavernHelperGzip.unpack(extra, in: task) == nil)
        #expect(StoryTavernHelperGzip.unpack(broken, in: task) == nil)
    }

    @Test func worldbookCatalogPreservesFilteredOwnerScopesWithoutIdentityIDs() throws {
        let session = UUID()
        let speaker = UUID()
        let player = UUID()
        func entry(_ name: String, owner: StoryWorldBook.Owner) -> StoryWorldBookRecord {
            var row = StoryWorldBookRecord(sessionID: owner.isGlobal ? nil : session, content: "body", groupName: name)
            var triggers = StoryWorldBook.Triggers()
            triggers.assignOwner(owner)
            row.triggers = triggers
            return row
        }
        let records = [
            entry("A", owner: .speaker(speaker)), entry("B", owner: .card("original")),
            entry("C", owner: .sharedCard("original")), entry("D", owner: .persona(player)),
            entry("E", owner: .global), entry("F", owner: .session)
        ]
        let bridge = StoryTavernWorldbookBridge(records: records, sessionID: session)
        let catalog = bridge.catalog(character: "renamed")
        #expect(catalog["character"] == ["A", "B", "C"])
        #expect(catalog["persona"] == ["D"])
        #expect(catalog["global"] == ["E"])
        #expect(catalog["chat"] == ["F"])
        let rows = records.compactMap(\.groupName).flatMap { bridge.entries($0) }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        #expect(!json.contains(speaker.uuidString) && !json.contains(player.uuidString) && !json.contains("original"))
        let update = try bridge.changes([["id": records[0].id, "content": "changed"]], name: "A")
        #expect(update.rows.first?.worldBookOwner == .speaker(speaker))
        let addition = try bridge.changes([["content": "extra"]], name: "D")
        #expect(addition.rows.first?.worldBookOwner == .persona(player))
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) {
            try bridge.changes([["content": "extra"]], name: "C")
        }
        let mixed = StoryTavernWorldbookBridge(records: records + [entry("D", owner: .session)], sessionID: session)
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) {
            try mixed.changes([["content": "extra"]], name: "D")
        }
    }

    @Test func taggedTemplatesChooseOneRouteAndRequireLocalAuthorization() throws {
        let data = Data(#"""
        {"scheduledTasks":[{"name":"engine","interval":3,"triggerTiming":"any_message",
          "commands":"<<taskjs>>window.XBTasks.find('engine')<</taskjs>>",
          "x":{"LittleWhiteBox":{"tpl":{"scaffold":[{"role":"system","text":"context"}]},
               "api":{"url":"https://fixture.invalid/api","api_key":"never-copy"},"autoEnabled":true}}},
          {"name":"panel","buttonActivated":true,"triggerTiming":"chat_changed","commands":"<<taskjs>>void 0<</taskjs>>",
           "x":{"presetStart":true}},
          {"name":"plain","interval":1,"commands":"/echo ok",
           "x":{"LittleWhiteBox":{"tpl":{"scaffold":[{"role":"user","text":"story"}]}}}}]}
        """#.utf8)
        let tasks = try StoryCustomScheduledTaskStore.importTaskJSON(data)
        #expect(tasks.count == 3)
        var engine = try #require(tasks.first)
        #expect(engine.usesBrowserHost && !engine.scaffold.isEmpty && engine.requiresModelBinding)
        #expect(!engine.autoRunsInBrowser && engine.assignedProfileID == nil)
        engine.assignedProfileID = UUID()
        #expect(!engine.autoRunsInBrowser)
        engine.automaticModelCallsAllowed = true
        #expect(engine.autoRunsInBrowser)
        engine.disabled = true
        #expect(!engine.autoRunsInBrowser)
        #expect(tasks[1].buttonActivated && tasks[1].presetStart && tasks[1].autoRunsInBrowser)
        #expect(!tasks[2].usesBrowserHost && !tasks[2].scaffold.isEmpty)
        let saved = try StoryCustomScheduledTaskStore.exportTaskJSON(engine)
        #expect(!String(decoding: saved, as: UTF8.self).contains("never-copy"))

        let segments = StorySTscriptCommandParser.segments(#"/pass "a | b" | /setvar key="x | key" | /setinput next {{pipe}}"#)
        #expect(segments.count == 3)
        #expect(StorySTscriptCommandParser.parseSegment(segments[0], pipe: nil) == .echo("a | b"))
        let dataOnly = "value | /trigger"
        #expect(StorySTscriptCommandParser.parseSegment(segments[1], pipe: dataOnly) == .setVariable(key: "x | key", value: dataOnly))
        #expect(StorySTscriptCommandParser.parseSegment(segments[2], pipe: dataOnly) == .setInput("next " + dataOnly))
        #expect(StorySTscriptCommandParser.segments(#"/echo {{a|b}} | /setvar answer y\|z"#) == ["/echo {{a|b}}", "/setvar answer y|z"])
        #expect(StorySTscriptCommandParser.parseSegment("/getglobalvar \"host key\"", pipe: nil) == .getGlobalVariable("host key"))
        #expect(StorySTscriptCommandParser.parseSegment("/setinput", pipe: dataOnly) == .setInput(dataOnly))
        #expect(StorySTscriptCommandParser.parseSegment("{{pipe}}", pipe: "/trigger") == nil)
    }

    @Test func helpersPreserveDataAndScriptStateWithoutConnectionOrAuthorization() async throws {
        let firstScope = try #require(StoryTavernScriptState.cardKey(scriptID: "same", scope: "A"))
        let otherScope = try #require(StoryTavernScriptState.cardKey(scriptID: "same", scope: "B"))
        #expect(firstScope != otherScope)
        #expect(StoryTavernScriptState.cardKey(scriptID: "same", scope: nil) == nil)
        let data = Data(#"""
        {"id":"s","type":"script","name":"Test","enabled":true,"content":"const value=getScriptId()",
         "button":{"enabled":true,"buttons":[{"name":"check"}]},"data":{"nested":{"value":15,"api_key":"drop"}}}
        """#.utf8)
        let mappings = try StoryTavernPluginMapper.importJSON(data)
        let item = try #require(mappings.first)
        let bundle = try #require(item.helperBundle)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try StoryPluginBundleStorage.publish(bundle, directory: dir)
        let saved = try #require(StoryPluginBundleStorage.load(forPluginID: item.spec.id, directory: dir))
        let raw = try #require(saved.helperScriptJSON)
        let projected = StoryTavernHostData.object(raw)
        #expect(!raw.contains("drop") && projected["content"] == nil && projected["id"] as? String == "s")
        let values = try #require(projected["data"] as? [String: Any])
        #expect((values["nested"] as? [String: Int])?["value"] == 15)
        let session = UUID()
        try await MainActor.run {
            try StoryTavernScriptState.save(["x": [1, 2], "automaticModelCallsAllowed": true, "auth": "drop"],
                                            key: "k", sessionID: session, directory: dir)
        }
        let actual = try #require(StoryTavernScriptState.load(session, directory: dir)["k"])
        #expect(actual.count == 1 && actual["x"] as? [Int] == [1, 2])
        #expect(StoryTavernScriptState.load(UUID(), directory: dir).isEmpty)
        try await MainActor.run {
            let path = StoryTavernScriptState.file(session, directory: dir)
            let key = "yuejing.chat.panelName"
            try StoryTavernScriptState.save(["name": "Lake"], key: key, sessionID: session, directory: dir)
            try StoryTavernScriptState.save(["name": "Harbor"], key: key, sessionID: session, directory: dir)
            let saved = StoryTavernScriptState.load(session, directory: dir)
            #expect(saved[key]?["name"] as? String == "Harbor")
            #expect(saved["k"]?["x"] as? [Int] == [1, 2])
            let room = StorySession(id: session, bookID: "", versionID: "", bookTitle: "Example",
                                    roleKind: .original, roleName: "Player", premise: "", opening: "",
                                    presetID: nil, createdAt: Date())
            for broken in [Data(), Data("{".utf8), Data("[]".utf8), Data(#"{"k":2}"#.utf8)] {
                try broken.write(to: path)
                #expect(throws: CocoaError.self) {
                    try StoryTavernScriptState.save(["name": "Overwrite"], key: key, sessionID: session, directory: dir)
                }
                #expect(try Data(contentsOf: path) == broken)
                let view = StoryTavernHookView(variables: [:], entries: [], rules: [], prompts: [], scriptData: broken,
                                               metadata: .init(sessionID: session, tipID: nil, json: Data("{}".utf8)))
                let frame = StoryTavernHookWorkspace(.init(
                    session: room, requestID: UUID(), revision: 0, count: 0, cutoff: 0, original: view, value: view,
                    originalGlobals: [:], globals: [:], pendingUser: nil, sourceAction: nil, hearingFrom: nil
                ))
                #expect(throws: CocoaError.self) { try frame.saveScriptData(["x": 3], key: "k") }
                #expect(!frame.hasChanges && frame.scriptData == broken)
            }
        }

        let turns: [StoryTurn] = [
            .init(id: UUID(), sequence: 1, action: "wait", narration: "start"),
            .init(id: UUID(), sequence: 2, action: "", narration: "private note", envelope: .init(kind: .system)),
            .init(id: UUID(), sequence: 3, action: "user", narration: "", envelope: .init(kind: .user, player: "first")),
            .init(id: UUID(), sequence: 4, action: "", narration: "answer", envelope: .init(kind: .assistant, speaker: "second")),
            .init(id: UUID(), sequence: 5, action: "private input", narration: "", envelope: .init(kind: .user, hidden: true))
        ]
        let projectedChat = StoryTavernChatProjection(turns: turns, name1: "P", name2: "C").contextJSON(sequence: 4)
        #expect(!projectedChat.contains("private") && StoryTavernChatProjection.lastMessageID(in: turns) == 3)
        #expect(StoryTavernChatProjection.messageID(for: turns[2].id, in: turns, isUser: true) == 2)
        #expect(StoryTavernChatProjection.messageID(for: turns[2].id, in: turns, isUser: false) == nil)
        let recent = StoryTavernChatProjection.json(turns: turns, name1: "P", name2: "C", rangeSpec: "-2-last")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(recent.utf8)) as? [[String: Any]])
        #expect(rows.compactMap { $0["name"] as? String } == ["first", "second"])
        #expect(rows.compactMap { $0["message_id"] as? Int } == [2, 3])
        #expect(StoryTavernChatProjection.json(turns: turns, name1: "P", name2: "C", rangeSpec: "bad") == "[]")
        try checkHearingProjection()
    }

    private func checkHearingProjection() throws {
        let first = StoryCastMember(name: "First")
        let second = StoryCastMember(name: "Second")
        var cast = StoryCast(playerName: "Player")
        cast.add(first)
        cast.add(second)
        cast.speakerID = first.id
        let room = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Meeting", roleKind: .original,
                                roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                profile: cast.applying(to: .init()))
        let key = first.id.uuidString
        let privateState = Data(#"{"raw":"private"}"#.utf8)
        var details = StoryMessageEnvelope(kind: .pair, player: "Player", speaker: "Witness",
            originalReply: Data(#"{"extra":{"source":"private"}}"#.utf8),
            userVariables: privateState, replyVariables: privateState, swipeIndex: 3,
            userHearing: [key: .absent], replyHearing: [key: .report("summary")])
        let source = StoryTurn(id: UUID(), sequence: 1, action: "private question", narration: "private answer", envelope: details)
        details.replyHearing = [key: .absent]
        let hidden = StoryTurn(id: UUID(), sequence: 2, action: "private", narration: "private", envelope: details)
        details.userHearing = nil
        let partial = StoryTurn(id: UUID(), sequence: 3, action: "heard", narration: "private", envelope: details)
        let editable = StoryTurn(id: UUID(), sequence: 4, action: "keep", narration: "visible")
        let history = [source, hidden, partial, editable]
        let heard = StoryTavernChatProjection.heardIncludingOpening(history, session: room)
        let scope = StoryTavernChatProjection.scopeKey(session: room, turns: history)
        #expect(scope == StoryTavernChatProjection.scopeKey(session: room, turns: heard))
        #expect(StoryTavernChatProjection.heardIncludingOpening(heard, session: room) == heard)
        let context = StoryTavernChatProjection(turns: heard, name1: "P", name2: "C", hearingScopeKey: scope)
        let json = context.contextJSON(sequence: 1)
        #expect(json.contains("summary") && json.contains("heard") && !json.contains("private"))
        let prepared = context.preparedContext()
        let rows = StoryTavernChatProjection.json(turns: heard, name1: "P", name2: "C")
        for (sequence, expected) in [(1, 0), (2, -1), (3, -1), (4, 3), (99, -1)] {
            let payload = prepared.contextJSON(sequence: sequence)
            #expect(payload.hasSuffix("\"chat\":\(rows)}") && !payload.contains("private"))
            let current = StoryTavernHostData.object(payload)["current"] as? Int
            #expect(current == expected)
        }
        let escaped = StoryTavernChatProjection(turns: heard, name1: "<P>", name2: "C")
            .preparedContext().contextJSON(sequence: 4)
        #expect(!escaped.contains("<") && StoryTavernHostData.object(escaped)["name1"] as? String == "<P>")
        var greeting = room
        greeting.customOpening = "opening"
        let opened = StoryTavernChatProjection.heardIncludingOpening(history, session: greeting)
        let withGreeting = StoryTavernChatProjection(turns: opened, name1: "P", name2: "C").preparedContext()
        #expect(StoryTavernHostData.object(withGreeting.contextJSON(sequence: 0))["current"] as? Int == 0)
        #expect(StoryTavernHostData.object(withGreeting.contextJSON(sequence: 4))["current"] as? Int == 4)
        let visible = try #require(StoryTavernHostData.object(json)["chat"] as? [[String: Any]])
        #expect(visible.compactMap { $0["message_id"] as? Int } == [0, 1, 2, 3])
        #expect(visible.compactMap { $0["is_hearing_projection"] as? Bool } == [true, true])
        #expect(visible.first?["swipe_id"] as? Int == 0)
        #expect(!context.allowsCardBridge(sequence: 1) && !context.allowsCardBridge(sequence: 2))
        #expect(!context.allowsCardBridge(sequence: 3) && context.allowsCardBridge(sequence: 4))
        let disabled = StoryTavernChatProjection(turns: heard, name1: "P", name2: "C", hearingScopeKey: scope, allowsSharing: false)
        #expect(!disabled.allowsCardBridge(sequence: 4) && !disabled.contextJSON(sequence: 4).contains("visible"))
        let denied = StoryTavernHostData.object(disabled.preparedContext().contextJSON(sequence: 4))
        #expect(denied["current"] as? Int == -1 && (denied["chat"] as? [Any])?.isEmpty == true)
        #expect(StoryTavernChatProjection.editableOriginals(history, session: room) == [editable.id: editable])
        #expect(StoryTavernChatProjection.editableOriginals(heard, session: room) == [editable.id: editable])
        let changed = StoryTurn(id: source.id, sequence: 1, action: source.action, narration: source.narration, envelope: details)
        #expect(StoryTavernChatProjection.scopeKey(session: room, turns: [changed, hidden, partial, editable]) != scope)
        var other = room
        other.profile?.cast?.speakerID = second.id
        #expect(StoryTavernChatProjection.scopeKey(session: other, turns: history) != scope)
        #expect(StoryTavernChatProjection.editableOriginals(history, session: other).count == history.count)
        #expect(StoryTavernChatProjection.includingOpening(history, session: room).first == source)
        #expect(StoryTavernChatProjection.heardIncludingOpening(history, session: other).first == source)
        var base = StoryWorldBookRecord(sessionID: room.id, keywords: ["visible"], content: "baseline", groupName: "Shared")
        base.rememberAnalysis(at: 2, inserted: false)
        base.content = "private"
        base.keywords = ["private"]
        var generated = StoryWorldBookRecord(sessionID: room.id, content: "private", groupName: "Later")
        generated.rememberAnalysis(at: 3, inserted: true)
        let start = room.heardTurns(history).first(where: \.isHearingProjection)?.sequence
        let safe = [base, generated].excludingAnalysis(from: start)
        let bridge = StoryTavernWorldbookBridge(records: safe, sessionID: room.id)
        #expect(bridge.catalog(character: "First")["names"] == ["Shared"])
        #expect(bridge.entries("Later").isEmpty && bridge.entries("Shared").first?["content"] as? String == "baseline")
        #expect(safe.first?.keywords == ["visible"] && base.keywords == ["private"])
    }

    @Test func worldbookChangesStayWithinTheVisibleSessionGroup() throws {
        let session = UUID()
        var local = StoryWorldBookRecord(sessionID: session, content: "local", groupName: "Cast", spoilerGuard: true)
        var trigger = StoryWorldBook.Triggers()
        trigger.sourceCard = "speaker"; trigger.sourceEntryID = "8"; trigger.label = "tag"
        trigger.sticky = 2; trigger.cooldown = 3; trigger.caseSensitive = true
        local.triggers = trigger
        let foreign = StoryWorldBookRecord(sessionID: UUID(), content: "foreign", groupName: "Cast")
        let global = StoryWorldBookRecord(content: "shared", groupName: "Common")
        let bridge = StoryTavernWorldbookBridge(records: [local, foreign, global], sessionID: session)
        #expect(bridge.catalog(character: "speaker")["character"] == ["Cast"])
        #expect(bridge.catalog(character: "other")["global"] == ["Common"])
        #expect(bridge.entries("Cast").count == 1 && bridge.entries("missing").isEmpty)
        var editedRow = try #require(bridge.entries("Cast").first)
        #expect(editedRow["uid"] as? Int == 8 && editedRow["comment"] as? String == "tag")
        editedRow["content"] = "edit"; editedRow["disable"] = true
        let changed = try bridge.changes([editedRow], name: "Cast")
        let edited = try #require(changed.rows.first)
        #expect(changed.originals == [local] && edited.id == local.id && !edited.enabled && edited.content == "edit")
        #expect(edited.triggers == trigger && edited.spoilerGuard)
        let refreshed = StoryTavernWorldbookBridge(records: [edited], sessionID: session)
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) {
            try refreshed.changes([editedRow], name: "Cast")
        }
        let added = try bridge.changes([["uid": 8, "content": "new"]], name: "Separate")
        let new = try #require(added.rows.first)
        #expect(UUID(uuidString: new.id) != nil && new.id != local.id && new.sessionID == session.uuidString)
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) { try bridge.changes([editedRow, editedRow], name: "Cast") }
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) {
            try bridge.changes([["id": foreign.id, "content": "drop"]], name: "Cast")
        }
        #expect(throws: StoryTavernWorldbookBridge.Failure.self) {
            try bridge.changes([["id": global.id, "content": "drop"]], name: "Common")
        }
    }

    @Test func regexChangesRequireCurrentSessionSnapshotAndRepresentableOptions() throws {
        let id = UUID()
        let local = StoryRegexRecord(sessionID: id, name: "local", pattern: "a", replacement: "b", stage: .display)
        let global = StoryRegexRecord(name: "global", pattern: "b", replacement: "c", stage: .source)
        let other = StoryRegexRecord(sessionID: UUID(), name: "hidden", pattern: "c", replacement: "d", stage: .display)
        let bridge = StoryTavernRegexBridge(records: [global, local, other], sessionID: id)
        #expect(bridge.originals == [local] && bridge.rows.count == 2 && !bridge.revision.isEmpty)
        var edit = try #require(bridge.rows.last)
        let unchanged = try bridge.replacement([edit], revision: bridge.revision)
        #expect(unchanged == [local])
        edit["replaceString"] = "updated"
        let added: [String: Any] = [
            "scope": "session", "script_name": "new", "find_regex": "/foo/gi", "replace_string": "{{match}}",
            "destination": ["display": false, "prompt": true]
        ]
        let changed = try bridge.replacement([edit, added], revision: bridge.revision)
        #expect(changed.count == 2 && changed[0].replacement == "updated" && changed[0].id == local.id)
        let second = try #require(changed.last)
        #expect(second.sessionID == id.uuidString && UUID(uuidString: second.id) != nil)
        #expect(second.stage == .promptHistory && second.pattern == "(?i)foo" && second.replacement == "$0")
        var literals = added
        literals["replace_string"] = "$& / $$ / $' / {{MATCH}}"
        let converted = try bridge.replacement([literals], revision: bridge.revision)
        #expect(converted.first?.replacement == "$& / $$ / $' / $0")
        #expect(throws: StoryTavernRegexBridge.Failure.self) { try bridge.replacement([], revision: "old") }
        #expect(throws: StoryTavernRegexBridge.Failure.self) {
            try bridge.replacement(bridge.rows, revision: bridge.revision)
        }
        #expect(throws: StoryTavernRegexBridge.Failure.self) {
            try bridge.replacement([edit, edit], revision: bridge.revision)
        }
        var unsupported = added
        unsupported["placement"] = [6]
        #expect(throws: StoryTavernRegexBridge.Failure.self) {
            try bridge.replacement([unsupported], revision: bridge.revision)
        }
        unsupported = added
        unsupported["find_regex"] = "/missing-global/i"
        #expect(throws: StoryTavernRegexBridge.Failure.self) {
            try bridge.replacement([unsupported], revision: bridge.revision)
        }
    }

    // A trusted first install may start immediately. A later reimport must
    // never revive a revoked grant, reuse it for a new graph or duplicate setup.
    @Test func workshopInstallAndMenuRespectLocalChoicesAcrossReopens() throws {
        typealias Store = StoryDeclarativePluginStorage
        let suite = "story-menu-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        func install(_ id: String, enabled: Bool = true, data: String = "v1") throws -> StoryDeclarativePluginSpec {
            let spec = StoryDeclarativePluginSpec(id: id, name: "山岚", enabled: !enabled, tools: [], rules: [],
                                                  scriptSource: "void 0;")
            var bundle = StoryPluginBundleStorage.Bundle(pluginID: id, files: [
                "index.js": Data("void 0;".utf8), "settings.js": Data(data.utf8)
            ])
            bundle.manifest = .init(json: #"{"js":"index.js","hooks":{"install":"first","enable":"open"}}"#)
            return try Store.install(spec, bundle: bundle, defaults: defaults, directory: dir,
                                     bundleDirectory: dir, enableNew: enabled)
        }
        func entries() -> [String] { Store.panelEntries(defaults: defaults, directory: dir).map(\.id) }
        let first = try install("north")
        let second = try install("south")
        let off = try install("west", enabled: false)
        #expect(first.enabled && second.enabled && !off.enabled)
        #expect(entries() == ["north", "south"])
        let ticket = try #require(Store.lifecycleTicket(forPluginID: first.id, defaults: defaults))
        #expect(Store.claimLifecycle(forPluginID: first.id, revision: ticket.revision, defaults: defaults) == ["install", "enable"])
        let same = try install(first.id, enabled: false)
        #expect(same.enabled)
        #expect(Store.lifecycleTicket(forPluginID: first.id, defaults: defaults) == nil)
        _ = try Store.change(same, enabled: false, defaults: defaults, directory: dir, bundleDirectory: dir)
        let again = try install(first.id)
        #expect(!again.enabled && entries() == ["south"])
        let changed = try install(second.id, data: "v2")
        #expect(!changed.enabled && entries().isEmpty)
        let old = try #require(try Store.pendingRollback(forPluginID: second.id, directory: dir))
        let restored = try Store.install(old.spec, bundle: old.bundle, version: old.version, defaults: defaults,
                                         directory: dir, bundleDirectory: dir, restoring: old.revision, enableNew: true)
        #expect(!restored.enabled && Store.loadEnabled(defaults: defaults, directory: dir).isEmpty)
        _ = try Store.change(restored, enabled: true, defaults: defaults, directory: dir, bundleDirectory: dir)
        #expect(entries() == ["south"])
        #expect(Store.lifecycleTicket(forPluginID: second.id, defaults: defaults)?.pending == ["enable"])
    }

    @Test func pluginInstallationSeparatesConsentFromImportedFlags() throws {
        let suite = "story-plugin-review-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let incoming = StoryDeclarativePluginSpec(id: "a", name: "test", enabled: true, tools: [], rules: [], scriptSource: "void 0;")
        var original = StoryPluginBundleStorage.Bundle(pluginID: incoming.id, files: ["index.js": Data("void 0;".utf8)])
        let raw = #"{"js":"index.js","extra":{"unrecognized":[1,false]},"hooks":{"install":"new","enable":"on","update":"changed","activate":"start"}}"#
        original.manifest = .init(json: raw)
        original.originalManifest = Data(raw.utf8)
        func install(_ spec: StoryDeclarativePluginSpec, _ files: StoryPluginBundleStorage.Bundle,
                     _ version: String) throws -> StoryDeclarativePluginSpec {
            try StoryDeclarativePluginStorage.install(spec, bundle: files, version: version, defaults: defaults,
                                                      directory: dir, bundleDirectory: dir)
        }
        func activate(_ spec: StoryDeclarativePluginSpec) throws {
            _ = try StoryDeclarativePluginStorage.change(spec, enabled: true, defaults: defaults, directory: dir, bundleDirectory: dir)
        }
        let first = try install(incoming, original, "1")
        #expect(!first.enabled && incoming.enabled)
        #expect(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults) == nil)
        #expect(!StoryDeclarativePluginStorage.hasRollback(forPluginID: first.id, directory: dir))
        try activate(first)
        let ticket = try #require(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults))
        #expect(ticket.pending == ["install", "enable"])
        let repeatInstall = try install(incoming, original, "1")
        #expect(repeatInstall.enabled)
        #expect(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults) == ticket)
        #expect(StoryDeclarativePluginStorage.claimLifecycle(forPluginID: first.id, revision: ticket.revision, defaults: defaults) == ticket.pending)
        #expect(StoryDeclarativePluginStorage.claimLifecycle(forPluginID: first.id, revision: ticket.revision, defaults: defaults) == [])
        _ = try install(incoming, original, "1")
        #expect(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults) == nil)
        var revised = original
        revised.files["helper.js"] = Data("export const value=1;".utf8)
        let priorMetadata = Data("previous import metadata".utf8)
        let dependencyUpdate = try StoryDeclarativePluginStorage.install(incoming, bundle: revised, version: "1",
            defaults: defaults, directory: dir, bundleDirectory: dir, previousMetadata: priorMetadata)
        #expect(!dependencyUpdate.enabled)
        let rollback = try #require(try StoryDeclarativePluginStorage.pendingRollback(forPluginID: first.id, directory: dir))
        #expect(rollback.bundle == original && rollback.bundle?.originalManifest == Data(raw.utf8))
        #expect(rollback.metadata == priorMetadata && rollback.version == "1" && !rollback.spec.enabled)
        #expect(rollback.spec.scriptSource == incoming.scriptSource)
        #expect(StoryDeclarativePluginStorage.claimLifecycle(forPluginID: first.id, revision: ticket.revision, defaults: defaults) == nil)
        try activate(dependencyUpdate)
        let changed = try #require(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults))
        #expect(changed.pending == ["update", "enable"] && changed.revision != ticket.revision)
        let invalid = dir.appendingPathComponent("occupied")
        try Data().write(to: invalid)
        #expect(throws: StoryPluginRemoteFetchError.bundleWriteFailed) {
            try StoryDeclarativePluginStorage.install(incoming, bundle: original, version: "not published",
                                                       defaults: defaults, directory: dir, bundleDirectory: invalid)
        }
        let intact = try StoryDeclarativePluginStorage.pendingRollback(forPluginID: first.id, directory: dir)
        #expect(intact?.revision == rollback.revision && intact?.bundle == original)
        #expect(StoryPluginBundleStorage.load(forPluginID: first.id, directory: dir) == revised)
        #expect(StoryDeclarativePluginStorage.lifecycleTicket(forPluginID: first.id, defaults: defaults) == changed)
        let versionUpdate = try install(incoming, revised, "2")
        #expect(!versionUpdate.enabled)
        try activate(versionUpdate)
        var replacement = incoming
        replacement.scriptSource = "void 1;"
        let updated = try install(replacement, revised, "2")
        #expect(!updated.enabled)
        #expect(throws: StoryPluginRemoteFetchError.self) { try activate(versionUpdate) }
        #expect(throws: StoryPluginRemoteFetchError.incompleteBundle) {
            try StoryDeclarativePluginStorage.install(rollback.spec, bundle: rollback.bundle, version: rollback.version,
                defaults: defaults, directory: dir, bundleDirectory: dir, restoring: rollback.revision)
        }
        let target = try #require(try StoryDeclarativePluginStorage.pendingRollback(forPluginID: first.id, directory: dir))
        #expect(target.version == "2" && target.spec.scriptSource == incoming.scriptSource)
        #expect(throws: StoryPluginRemoteFetchError.incompleteBundle) {
            try StoryDeclarativePluginStorage.install(replacement, bundle: target.bundle, version: target.version,
                defaults: defaults, directory: dir, bundleDirectory: dir, restoring: target.revision)
        }
        let restored = try StoryDeclarativePluginStorage.install(target.spec, bundle: target.bundle, version: target.version,
            defaults: defaults, directory: dir, bundleDirectory: dir, previousMetadata: priorMetadata, restoring: target.revision)
        #expect(!restored.enabled && restored.scriptSource == incoming.scriptSource)
        let reverse = try #require(try StoryDeclarativePluginStorage.pendingRollback(forPluginID: first.id, directory: dir))
        #expect(reverse.revision != target.revision && reverse.metadata == priorMetadata)
        #expect(reverse.spec.scriptSource == replacement.scriptSource && reverse.bundle == revised)
        let removed = try StoryDeclarativePluginStorage.change(restored, enabled: nil, defaults: defaults,
                                                               directory: dir, bundleDirectory: dir)
        #expect(removed.isEmpty && StoryPluginBundleStorage.load(forPluginID: updated.id, directory: dir) == nil)
        #expect(!StoryDeclarativePluginStorage.hasRollback(forPluginID: first.id, directory: dir))
    }

    @Test func failedLegacyMigrationNeverDropsSourceOrHydratesOrphans() throws {
        let suite = "story-plugin-legacy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocked = dir.appendingPathComponent("file")
        try Data("occupied".utf8).write(to: blocked)
        let legacy = StoryDeclarativePluginSpec(id: "legacy", name: "legacy", enabled: true,
                                                tools: [], rules: [], scriptSource: "  void 0;\n")
        let plain = StoryDeclarativePluginSpec(id: "plain", name: "plain", enabled: true, tools: [], rules: [])
        let original = try JSONEncoder().encode([legacy, plain])
        defaults.set(original, forKey: StoryDeclarativePluginStorage.defaultsKey)
        let failed = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: blocked)
        #expect(failed.first?.scriptSource == legacy.scriptSource)
        #expect(defaults.data(forKey: StoryDeclarativePluginStorage.defaultsKey) == original)
        let orphan = StoryDeclarativePluginStorage.scriptFileURL(forPluginID: plain.id, directory: dir)
        try Data("stale".utf8).write(to: orphan)
        let migrated = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: dir)
        #expect(migrated.first?.enabled == true && migrated.last?.scriptSource == nil)
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: dir).first?.scriptSource == legacy.scriptSource)
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: dir).last?.scriptSource == nil)
        #expect(!StoryDeclarativePluginStorage.hasExternalScript(forPluginID: plain.id, defaults: defaults, directory: dir))
        #expect(FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test func settingsHintsProjectOnlyDeclaredMetadataAndDecodeOlderManifests() throws {
        let legacy = #"{"name":"old","loadingOrder":0,"requires":[],"dependencies":[],"optional":[]}"#
        let old = try JSONDecoder().decode(StoryTavernManifest.self, from: Data(legacy.utf8))
        #expect(old.settingsFields == nil)
        let manifest = StoryTavernManifest(json: #"""
        {"name":"renamed","settings_schema":{"properties":{
          "paper":{"title":"纸张","scope":"preset","default":"excluded","readOnly":true},
          "privateField":{"title":"excluded","format":"password","description":"excluded","value":"excluded"}
        }}}
        """#)
        let rows = try #require(manifest.settingsFields)
        #expect(rows.count == 2 && rows[0].label == "纸张" && rows[0].readOnly && rows[0].scope == "preset")
        #expect(rows[1].hidden && rows[1].description == nil)
        let encoded = try JSONEncoder().encode(manifest)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("excluded"))
        let listed = StoryTavernManifest(json: #"{"settings":{"fields":[{"id":"a","requires_reload":true}]}}"#)
        #expect(listed.settingsFields?.first?.requiresReload == true)
        let untyped = StoryTavernManifest(json: #"{"settings":{"cache":true}}"#)
        #expect(untyped.settingsFields == nil)
    }

    @Test func manifestSingleModuleUsesHostBindingsWithoutFetchingHostFiles() async throws {
        let oldJSON = #"{"name":"legacy","loadingOrder":0,"requires":[],"dependencies":[],"optional":[]}"#
        let legacy = try JSONDecoder().decode(StoryTavernManifest.self, from: Data(oldJSON.utf8))
        #expect(legacy.hooks == nil && legacy.repositoryAlias == nil)
        let exported = StoryTavernManifest(json: #"""
        {"name":"Alias","js":"main.js","homePage":"https://github.com/example/Repo.git",
         "requires":"legacy","optional":false,"hooks":{"activate":"start","clean":"clear","enable":false,"unknown":"other"}}
        """#)
        #expect(exported.repositoryAlias == "Repo" && exported.hooks == ["activate":"start","clean":"clear"])
        #expect(exported.requires.isEmpty && exported.optional.isEmpty)
        let publicData = try JSONEncoder().encode(exported)
        #expect(!String(decoding: publicData, as: UTF8.self).contains("github"))
        #expect(try JSONDecoder().decode(StoryTavernManifest.self, from: publicData) == exported)
        let dynamic = StoryTavernRemoteInstaller.rewriteHostImports(in:
            #"const p='/scripts/openai.js'; const api=await import(p); const example='import(p)'; foo.import(p);"#)
        #expect(dynamic.contains("await window.__yjImportHost(p)"))
        #expect(dynamic.contains("example='import(p)'") && dynamic.contains("foo.import(p)"))
        let moduleURL = try #require(URL(string: "https://fixture.invalid/pkg/sub/main.js"))
        let mixed = StoryTavernRemoteInstaller.rewriteHostImports(in: #"""
        import {eventSource as local} from './events.js';
        import {getContext as privateContext} from '../st-context.js';
        import {eventSource, event_types} from '/scripts/events.js';
        import {getContext} from '/scripts/st-context.js';
        import {getApiUrl, modules, doExtrasFetch as request} from '../../scripts/extensions.js';
        """#, source: moduleURL, root: "/pkg")
        #expect(mixed.contains("from './events.js'") && mixed.contains("from '../st-context.js'"))
        #expect(mixed.contains("window.__stScriptModule") && mixed.contains("window.__stExtensionsModule"))
        #expect(mixed.contains("doExtrasFetch: request") && !mixed.contains("from '/scripts/"))
        let source = "https://fixture.invalid/extension/manifest.json"
        let result = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: source) { url in
            switch url.lastPathComponent {
            case "manifest.json":
                return Data(#"""
                {"name":"ordered","js":"main.js","loading_order":"-8","requires":["a"],"dependencies":{"b":"*"},
                 "optional":["c"],"generate_interceptor":"beforeRequest"}
                """#.utf8)
            case "main.js":
                return Data(#"""
                import { getContext as getLive, extension_settings } from '../scripts/extensions.js';
                import * as tools from '/scripts/tool-calling.js';
                import { name1 as currentPlayer, eventSource as bus } from '/script.js';
                import { default as context } from '/scripts/st-context.js';
                export {default as current} from '/scripts/st-context.js';
                const host=await import('../script.js');
                export function beforeRequest(chat){chat.push({mes:'test'});}
                """#.utf8)
            default: throw URLError(.unsupportedURL)
            }
        }
        let bundle = try #require(result.first?.bundle)
        let metadata = try #require(bundle.manifest)
        #expect(metadata.name == "ordered" && metadata.loadingOrder == -8)
        #expect(metadata.requires == ["a"] && metadata.dependencies == ["b"] && metadata.optional == ["c"])
        #expect(metadata.interceptor == "beforeRequest" && bundle.files.count == 1)
        let js = String(decoding: try #require(bundle.files["main.js"]), as: UTF8.self)
        let digest = StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)
        let script = "window.__yjModuleFor(window.__stScriptModule,'\(digest)')"
        let context = "window.__yjModuleFor(window.__stContextModule,'\(digest)')"
        #expect(js.contains("const { default: context } = \(context);"))
        #expect(js.contains("\(context).default;") && js.contains(" as current };"))
        #expect(js.contains("getContext: getLive") && js.contains("window.__yjModuleFor(window.__stExtensionsModule,'\(digest)')"))
        #expect(js.contains("const {eventSource: bus} = \(script);"))
        #expect(js.contains("window.__yjWatchHostValue?.('name1',()=>{currentPlayer = window.__stScriptModule.name1;},'\(digest)');"))
        #expect(js.contains("const tools = window.__stToolsModule") && js.contains("Promise.resolve(\(script))"))
        #expect(!js.contains("import.meta"))
        let examples = #"// import '../script.js';"#
        #expect(StoryTavernRemoteInstaller.rewriteHostImports(in: examples) == examples)
        let package = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: source) { url in
            guard url.host == "fixture.invalid", url.path.hasPrefix("/extension/") else { throw CancellationError() }
            switch url.lastPathComponent {
            case "manifest.json": return Data(#"{"name":"fixture","js":"main.js","css":"ui/site.css"}"#.utf8)
            case "main.js": return Data(#"""
                import { renderExtensionTemplateAsync } from '/scripts/extensions.js';
                import './child.js';
                const html = await renderExtensionTemplateAsync('third-party/fixture','ui/panel');
                const defaults = await fetch(new URL('./data.json',import.meta.url));
                const remote = fetch('https://outside.invalid/ignore.json');
                const outside = fetch('../ignore.json');
                """#.utf8)
            case "child.js": return Data("import './main.js'; export const ready = true;".utf8)
            case "panel.html": return Data(#"<div><img src="picture.png"></div>"#.utf8)
            case "site.css": return Data("@import './part.css'; .icon { background: url(./picture.png); }".utf8)
            case "part.css": return Data("@import './more.css'".utf8)
            case "more.css": return Data("@import './part.css'".utf8)
            case "picture.png": return Data([1, 2, 3])
            case "data.json": return Data("{}".utf8)
            default: throw CancellationError()
            }
        }
        let archive = try #require(package.first?.bundle)
        #expect(archive.files["ui/panel.html"] != nil && archive.files["data.json"] != nil)
        #expect(archive.files["main.js"] != nil && archive.files["child.js"] != nil)
        #expect(archive.files["ui/part.css"] != nil && archive.files["ui/more.css"] != nil)
        #expect(archive.missingAssetCount == 0 && archive.cssPath == "ui/site.css")
        #expect(StoryPluginBundleStorage.asset(in: archive, path: "ui/picture.png")?.mimeType == "image/png")
        #expect(StoryPluginBundleStorage.asset(in: archive, path: "ui/site.css")?.mimeType == "text/css; charset=utf-8")
        #expect(StoryPluginBundleStorage.asset(in: archive, path: "../ui/picture.png") == nil)
    }

    @Test func activeScriptBindingsKeepNativeToolsAndPreventReplay() throws {
        let server = try #require(StoryTavernServerAddress(" https://fixture.invalid:7443/tavern/ "))
        #expect(server.url.absoluteString == "https://fixture.invalid:7443/tavern/" && !server.usesHTTP)
        #expect(StoryTavernServerAddress("http://[::1]:8000/")?.usesHTTP == true)
        for invalid in ["file:///tmp/site", "javascript:void(0)", "https://user:pass@fixture.invalid/",
                        "https://fixture.invalid/?token=discard", "https://fixture.invalid/#state"] {
            #expect(StoryTavernServerAddress(invalid) == nil)
        }
        var preset = StoryPresetVersion(summary: .init(id: "p", name: "Preset", canSelect: true),
                                        entries: [], issues: [], parameters: [:], ignoredFields: [], regexRules: [])
        preset.toolBindingsJSON = #"{"a":{"enabled":false,"code":"return {}"}}"#
        #expect(!preset.hasBrowserProcessors)
        preset.toolBindingsJSON = #"{"a":{"enabled":true,"valid":true,"code":"return {}"}}"#
        #expect(preset.hasBrowserProcessors)
        #expect(!preset.needsBrowserProcessing(allowTools: false))
        preset.toolBindingsJSON = nil
        preset.spresetJSON = #"{"FinalRequestProcessing":{"enabled":true,"script":"return request"}}"#
        #expect(preset.hasBrowserProcessors)
        #expect(preset.needsBrowserProcessing(allowTools: false))
        let original = Data(#"{"tools":[{"function":{"name":"native"}}]}"#.utf8)
        let input = Data(#"""
        {"tools":[{"function":{"name":"native"}},{"function":{"name":"helper"}}],
         "tool_choice":{"type":"function","function":{"name":"helper"}},"Authorization":"private","api_key":"secret"}
        """#.utf8)
        let result = StoryToolCoordinationGuard.reconcile(originalBody: original, pluginBody: input,
                                                          nativeToolNames: ["native"], registeredScriptTools: ["helper"])
        #expect(!result.disablesNativeToolLoop && result.nativeToolsPreserved)
        #expect(StoryToolCoordinationGuard.nativeToolNames(fromBody: result.mergedBody) == ["native", "helper"])
        let text = String(decoding: result.mergedBody, as: UTF8.self)
        #expect(!text.contains("secret") && !text.contains("private"))
        let next = try #require(StoryToolCoordinationGuard.nativeFollowUpBody(result.mergedBody, scriptTools: ["helper"]))
        #expect(StoryToolCoordinationGuard.nativeToolNames(fromBody: next) == ["native"])
        #expect(!String(decoding: next, as: UTF8.self).contains("tool_choice"))
        let unbound = StoryToolCoordinationGuard.reconcile(originalBody: original, pluginBody: input, nativeToolNames: ["native"])
        #expect(unbound.disablesNativeToolLoop)
        let metadata = Data(#"""
        {"model":"selected","apiKey":"discard","customIncludeHeaders":{"x":"discard"},
         "customAPI":{"proxyPassword":"discard","baseURL":"discard","mode":"keep"},
         "tools":[{"function":{"parameters":{"properties":{"url":{"type":"string"}}}}}]}
        """#.utf8)
        let visible = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(metadata)
        let cleaned = StoryToolCoordinationGuard.reconcile(originalBody: original, pluginBody: metadata, nativeToolNames: [])
        for bytes in [visible, cleaned.mergedBody] {
            let data = String(decoding: bytes, as: UTF8.self)
            #expect(!data.contains("discard"))
            #expect(data.contains("keep") && data.contains("url"))
        }
        #expect(StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(Data("raw".utf8)) == Data("{}".utf8))
        func approval(_ json: String, attempt: Int = 0) -> StoryToolCoordinationGuard.ModelApproval? {
            StoryToolCoordinationGuard.approvalForBackendFetch(
                previousAttempts: attempt, originalBody: metadata, mergedBody: Data(json.utf8), configuredModel: "selected"
            )
        }
        let main = #"{"model":"selected","messages":[{"role":"user","content":"ready"}]}"#
        #expect(approval(main) == nil)
        #expect(approval(main, attempt: 1) == .additional)
        #expect(approval(main, attempt: 2) == .additional)
        #expect(approval(#"{"model":"another"}"#) == .changedModel)
        #expect(approval(#"{"model":"selected","n":1}"#) == nil)
        #expect(approval(#"{"model":"selected","n":2}"#) == .multipleCandidates)
        #expect(approval(#"{"generationConfig":{"candidateCount":3}}"#) == .multipleCandidates)
        #expect(approval("invalid") == .script)
    }
}
