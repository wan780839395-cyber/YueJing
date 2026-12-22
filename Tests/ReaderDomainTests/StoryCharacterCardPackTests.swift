import Foundation
import Testing
@testable import ReaderDomain

struct StoryCharacterCardPackTests {
    private typealias Pack = StoryCharacterCardPack
    private typealias Object = [String: Any]

    private func location() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func html(_ object: Object) throws -> Data {
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let base64 = bytes.base64EncodedString(options: .lineLength64Characters)
        return Data("""
        <!doctype html>
        <!-- <script id=payload type=application/json>ignored</script> -->
        <title>Test</title><div data-note="fake > marker"></div>
        <script>throw new Error('reader must not execute this');</script>
        <SCRIPT type='application/json' id = "payload">
        \(base64)
        </SCRIPT>
        """.utf8)
    }

    private var payload: Object {
        let one: Object = ["type": "script", "id": "new", "name": "New", "enabled": true, "content": "  void '新';\n",
                           "data": ["label": "ok", "api_key": "omitted"]]
        let two: Object = ["type": "script", "id": "other", "name": "Existing", "enabled": true,
                           "content": "void 'changed';", "data": ["label": "different"]]
        return ["meta": ["revision": 1], "script01": one, "script02": two, "proseSpec": "规范 🌕\n下一行"]
    }

    private var fixture: Data {
        Data(#"""
        {"spec":"chara_card_v3","spec_version":"3.0","data":{
          "name":"Test","description":"合成","first_mes":"","alternate_greetings":["备用🦊","别的开场"],
          "system_prompt":"unchanged","extensions":{
            "opaque":{"n":7},"helperScriptsAllowed":true,
            "tavern_helper":{"scripts":[
              {"name":"empty","content":""},
              {"type":"folder","enabled":false,"children":[
                {"id":"one","name":"Existing","enabled":true,"content":"void 1;","data":{"label":"keep"}}]},
              {"id":"two","name":"Existing","enabled":true,"content":"void 2;"}
            ]},
            "regex_scripts":[{"id":"r","scriptName":"one","findRegex":"/x/g","replaceString":"","placement":[2]}]},
          "character_book":{"entries":[
            {"id":1,"comment":"重复名","content":"","enabled":false},
            {"id":2,"comment":"重复名","content":"原文🌱","keys":["seed"],"extensions":{"depth":3}}]}}}
        """#.utf8)
    }

    @Test func parserAcceptsOnlyOneExplicitInlineDataBlock() throws {
        var reader = try StoryCharacterCardPayload(html: html(payload))
        let object = try reader.read()
        #expect(object["proseSpec"] as? String == "规范 🌕\n下一行")
        let encoded = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
        let tag = "<script id=payload type=application/json>\(encoded)</script>"
        func read(_ text: String) throws {
            var parser = try StoryCharacterCardPayload(html: Data(text.utf8))
            _ = try parser.read()
        }
        #expect(throws: Pack.Failure.ambiguous) { try read(tag + tag) }
        #expect(throws: Pack.Failure.missing) { try read("<textarea>" + tag + "</textarea>") }
        #expect(throws: Pack.Failure.missing) { try read("<div data-x='\(tag)'></div>") }
        #expect(throws: Pack.Failure.malformed) { try read("<script id=payload type=application/json>!bad!</script>") }
        #expect(throws: Pack.Failure.malformed) { try read(tag.replacingOccurrences(of: "id=", with: "src=x id=")) }
        #expect(throws: Pack.Failure.malformed) { try read(tag.replacingOccurrences(of: "application/json", with: "text/plain")) }
        #expect(throws: Pack.Failure.unreadable) { try StoryCharacterCardPayload(html: Data([0xff])) }
    }

    @Test func packageDefaultsSkipEverythingAndConflictsNeedAnExactExistingTarget() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let card = try await archive.importCard(fixture)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        let hiddenFolder: Object = ["type": "script", "id": "new", "name": "new",
                                    "content": "void 1;", "children": [["content": "void 2;"]]]
        let hidden = try html(["meta": [:] as Object, "script01": hiddenFolder])
        await #expect(throws: Pack.Failure.malformed) { try await archive.inspectPack(cardID: id, html: hidden) }
        #expect(pack.scripts.map(\.id) == ["script01", "script02"])
        #expect(pack.scripts.last?.conflicts.map(\.id) == [0, 1])
        #expect(pack.scripts.last?.conflicts.map(\.enabled) == [false, true])
        #expect(!Pack.Selection().hasChanges)
        await #expect(throws: Pack.Failure.noSelection) { try await archive.buildPack(pack, selection: .init()) }
        var settings = Pack.Selection()
        settings.scripts["script02"] = .append
        await #expect(throws: Pack.Failure.conflict) { try await archive.buildPack(pack, selection: settings) }
        settings.scripts["script02"] = .replaceContent(2)
        await #expect(throws: Pack.Failure.conflict) { try await archive.buildPack(pack, selection: settings) }
        settings.scripts["script02"] = .replaceContent(0)
        settings.scripts["script01"] = .append
        let result = try await archive.buildPack(pack, selection: settings)
        let revised = try StoryTavernCardParser.parse(data: result.file.data)
        #expect(result.added == 1 && result.replaced == 1 && !result.appendedProse)
        #expect(revised.helperScripts.map(\.id) == ["one", "two", "new"])
        #expect(revised.helperScripts.map(\.enabled) == [false, true, true])
        #expect(revised.helperScripts.map(\.content) == ["void 'changed';", "void 2;", "  void '新';\n"])
        #expect(revised.helperScripts.first?.helperScriptJSON?.contains("keep") == true)
        #expect(revised.fields.enabledHelperScripts.isEmpty && revised.fields.helperScriptsAllowed == nil)
        #expect(revised.regexRules == card.regexRules && revised.systemPrompt == card.systemPrompt)
        #expect(revised.sessionOpening == "备用🦊")
        #expect(revised.worldBookEntries.map(\.content) == ["原文🌱"])
        let text = String(decoding: result.file.data, as: UTF8.self)
        #expect(!text.contains("omitted") && !text.contains("helperScriptsAllowed") && text.contains("opaque"))
        #expect(try await archive.original(id: id) == fixture)
    }

    @Test func generatedHelperIDsPreserveLaterExplicitIDsAndSeparateButtonsDataAndConsent() throws {
        let data = Data(#"""
        {"name":"Example","extensions":{"tavern_helper":{"scripts":[
          {"content":"void 0;","data":{"index":0}},
          {"id":"a","name":"Repeated","content":"void 1;","data":{"index":1}},
          {"children":[{"id":" a ","name":"Repeated","content":"void 2;","data":{"index":2},
                        "button":{"enabled":true,"buttons":[{"name":"two","visible":true}]}}]},
          {"id":"a-2","content":"void 3;","data":{"index":3}},
          {"id":"card-script-1","content":"void 4;","data":{"index":4}},
          {"id":"a-3","content":""}
        ]}}}
        """#.utf8)
        let card = try StoryTavernCardParser.parse(data: data)
        let ids = ["card-script-1-2", "a", "a-4", "a-2", "card-script-1"]
        #expect(card.rekeyedHelperCount == 2 && card.helperScripts.map(\.id) == ids)
        for (index, row) in card.helperScripts.enumerated() {
            let helper = StoryTavernHostData.object(row.helperScriptJSON)
            #expect(helper["id"] as? String == row.id)
            let stored = try #require(helper["data"] as? Object)
            #expect(stored["index"] as? Int == index)
            #expect((helper["button"] != nil) == (index == 2))
        }
        var first = card.fields
        first.helperScriptsAllowed = true
        first.setScriptIncluded(false, id: "a-4")
        #expect(first.enabledHelperScripts.map(\.id) == ids.filter { $0 != "a-4" })
        let other = try StoryTavernCardParser.parse(data: data).fields
        #expect(other.enabledHelperScripts.isEmpty && other.helperScripts == first.helperScripts)
    }

    @Test func sameNameAndIDCannotTransferConsentWhenCardOrScriptBytesChange() throws {
        let card = try StoryTavernCardParser.parse(data: fixture)
        var fields = card.fields
        fields.helperScriptsAllowed = true
        fields.name = "Renamed"
        fields.setRegexEnabled(false, at: 0)
        let unchanged = fields.helperScripts
        fields.helperScripts = unchanged
        #expect(fields.enabledHelperScripts.map(\.id) == ["two"])
        let saved = try JSONEncoder().encode(fields)
        var reopened = try JSONDecoder().decode(StoryCardFields.self, from: saved)
        #expect(reopened.enabledHelperScripts.map(\.id) == ["two"])
        reopened.sourceID = "different-card"
        #expect(reopened.helperScriptsAllowed == nil && reopened.enabledHelperScripts.isEmpty)
        fields.helperScripts?[1].helperScriptJSON = #"{"id":"two","data":{"n":1}}"#
        #expect(fields.helperScriptsAllowed == nil && fields.enabledHelperScripts.isEmpty)
        fields.helperScripts = [.init(id: "two", name: "Existing", content: "void 'é';", enabled: true)]
        fields.helperScriptsAllowed = true
        fields.helperScripts = [.init(id: "two", name: "Existing", content: "void 'e\u{301}';", enabled: true)]
        #expect(fields.helperScriptsAllowed == nil && fields.enabledHelperScripts.isEmpty)
    }

    @Test func appendCannotStealAnIDFromAFolderOrAnEmptyPlaceholder() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let data = Data(#"""
        {"name":"Fixture","extensions":{"tavern_helper":{"scripts":[
            {"id":" new ","type":"folder","children":[{"id":"other","content":""}]}
        ]}}}
        """#.utf8)
        let card = try await archive.importCard(data)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        #expect(pack.counts.scripts == 0 && pack.scripts.map(\.hasReservedID) == [true, true])
        for script in pack.scripts {
            var options = Pack.Selection()
            options.scripts[script.id] = .append
            await #expect(throws: Pack.Failure.conflict) { try await archive.buildPack(pack, selection: options) }
        }
        #expect(try await archive.original(id: id) == data)
    }

    @Test func mismatchedLegacyCopiesBlockOnlyTheSelectedChanges() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        var raw = try #require(JSONSerialization.jsonObject(with: fixture) as? Object)
        let body = try #require(raw["data"] as? Object)
        raw["extensions"] = ["tavern_helper": ["scripts": [["content": "old"]]]]
        raw["character_book"] = ["entries": [["content": "different"]]]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let card = try await archive.importCard(data)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        var options = Pack.Selection()
        options.scripts["script01"] = .append
        await #expect(throws: Pack.Failure.divergentCopies) { try await archive.buildPack(pack, selection: options) }
        options.scripts = [:]
        options.proseTarget = 1
        await #expect(throws: Pack.Failure.divergentCopies) { try await archive.buildPack(pack, selection: options) }
        #expect(try await archive.original(id: id) == data)
        raw["character_book"] = body["character_book"]
        let mirrored = try JSONSerialization.data(withJSONObject: raw)
        let next = try await archive.importCard(mirrored)
        let nextID = try #require(next.sourceID)
        let compatible = try await archive.inspectPack(cardID: nextID, html: html(payload))
        let result = try await archive.buildPack(compatible, selection: options)
        let check = try #require(JSONSerialization.jsonObject(with: result.file.data) as? Object)
        let inner = try #require(check["data"] as? Object)
        let book = try #require(inner["character_book"] as? Object)
        let outer = try #require(check["character_book"] as? Object)
        let expected = try JSONSerialization.data(withJSONObject: book, options: .sortedKeys)
        let actual = try JSONSerialization.data(withJSONObject: outer, options: .sortedKeys)
        #expect(actual == expected && result.appendedProse && result.added == 0)
    }

    @Test func proseIsOnlyAppendedToTheChosenWorldBookRowIncludingAnEmptyOriginal() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let card = try await archive.importCard(fixture)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        #expect(pack.targets.map(\.id) == [0, 1] && pack.targets.map(\.enabled) == [false, true])
        var settings = Pack.Selection()
        settings.proseTarget = 0
        let first = try await archive.buildPack(pack, selection: settings)
        let empty = try StoryTavernCardParser.parse(data: first.file.data)
        #expect(empty.worldBookEntries.map(\.content) == ["规范 🌕\n下一行", "原文🌱"])
        #expect(empty.worldBookEntries.map(\.enabled) == [false, true])
        settings.proseTarget = 1
        let second = try await archive.buildPack(pack, selection: settings)
        let revised = try StoryTavernCardParser.parse(data: second.file.data)
        #expect(revised.worldBookEntries.map(\.content) == ["原文🌱\n\n规范 🌕\n下一行"])
        #expect(revised.worldBookEntries.first?.keywords == ["seed"])
        #expect(revised.firstMessage.isEmpty && revised.systemPrompt == "unchanged")
        #expect(revised.helperScripts == card.helperScripts)
        settings.proseTarget = 7
        await #expect(throws: Pack.Failure.incompatible) { try await archive.buildPack(pack, selection: settings) }
    }

    // A gap in the author's table must not shift a selected world-book destination.
    @Test func mixedEmbeddedBookPatchesOnlyTheChosenPhysicalRow() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let raw = Data(#"""
        {"name":"巡夜人","character_book":{"entries":[null,{"content":"原条目","enabled":false},
          "gap",{"content":"灯下","keys":["夜"],"vendor":{"style":8}}]}}
        """#.utf8)
        let card = try await archive.importCard(raw)
        let id = try #require(card.sourceID)
        #expect(card.worldBookEntries.map(\.enabled) == [false, true])
        let pack = try await archive.inspectPack(cardID: id, html: html(["meta": Object(), "proseSpec": "新段落"]))
        #expect(pack.targets.map(\.id) == [1, 3])
        var selection = Pack.Selection()
        selection.proseTarget = 3
        let result = try await archive.buildPack(pack, selection: selection)
        let saved = try await archive.saveNewVersion(result)
        #expect(saved.worldBookEntries.map(\.content) == ["原条目", "灯下\n\n新段落"])
        #expect(saved.worldBookEntries.last?.keywords == ["夜"])
        let output = try #require(try JSONSerialization.jsonObject(with: result.file.data) as? Object)
        let body = try #require(output["data"] as? Object)
        let book = try #require(body["character_book"] as? Object)
        let rows = try #require(book["entries"] as? [Any])
        try #require(rows.count == 4)
        #expect(rows[0] is NSNull && rows[2] as? String == "gap")
        #expect((rows[1] as? Object)?["enabled"] as? Bool == false)
        #expect((rows[3] as? Object)?["vendor"] as? [String: Int] == ["style": 8])
        #expect(try await archive.original(id: id) == raw)
    }

    @Test func missingOrStaleSourcesCannotPublishAChangedBuild() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let card = try await archive.importCard(fixture)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        var settings = Pack.Selection()
        settings.scripts["script01"] = .append
        let output = try await archive.buildPack(pack, selection: settings)
        try await archive.remove(id: id)
        await #expect(throws: Pack.Failure.changed) { try await archive.buildPack(pack, selection: settings) }
        await #expect(throws: Pack.Failure.changed) { try await archive.saveNewVersion(output) }
        #expect(try await archive.summaries().isEmpty)
    }

    @Test func newPNGInCatalogDoesNotReplaceTheSourceOrGrantScriptPermission() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let original = try StoryCharacterCardPNG.embedding(fixture, version: "V3", in: EPUBTestSupport.pngData())
        let card = try await archive.importCard(original)
        let id = try #require(card.sourceID)
        let url = root.appendingPathComponent("synthetic.html")
        let package = try html(payload)
        try package.write(to: url)
        let pack = try await archive.inspectPack(cardID: id, at: url)
        #expect(pack.supportsPNG && pack.counts.alternates == 2)
        try FileManager.default.removeItem(at: url)
        var settings = Pack.Selection()
        settings.scripts["script01"] = .append
        settings.includePNG = true
        let output = try await archive.buildPack(pack, selection: settings)
        let saved = try await archive.saveNewVersion(output)
        #expect(saved.sourceID != id && saved.originalData == output.file.pngData)
        #expect(saved.fields.enabledHelperScripts.isEmpty && saved.helperScripts.count == 3)
        #expect(try await archive.original(id: id) == original)
        await #expect(throws: Pack.Failure.duplicate) { try await archive.saveNewVersion(output) }
        #expect(try await archive.summaries().count == 2)
    }

    @Test func editedPNGRemovesAllStaleCarriersAndChecksumsTheImageAndTrailingChunks() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let original = try StoryCharacterCardPNG.embedding(fixture, version: "V3", in: EPUBTestSupport.pngData())
        var imageData = Data()
        try StoryCharacterCardPNG.inspect(original) { chunk in
            if chunk.type == "IDAT" { imageData.append(original[chunk.range]) }
        }
        let card = try await archive.importCard(original)
        var fields = card.fields
        fields.name = "新版🌙"
        let output = try await archive.exportEditedCard(fields, includingPNG: true)
        let png = try #require(output.pngData)
        var keys: [String] = [], currentImage = Data()
        try StoryCharacterCardPNG.inspect(png) { chunk in
            if chunk.type == "IDAT" { currentImage.append(png[chunk.range]) }
            guard chunk.type == "tEXt" else { return }
            let payload = png[chunk.payload]
            let nul = try #require(payload.firstIndex(of: 0))
            keys.append(String(decoding: payload[..<nul], as: UTF8.self))
            let data = try #require(Data(base64Encoded: payload[(nul + 1)...]))
            #expect(data == output.data)
        }
        #expect(!currentImage.isEmpty && currentImage == imageData && keys == ["chara", "ccv3"])
        let parsed = try StoryTavernCardParser.parse(data: png)
        #expect(parsed.name == "新版🌙" && parsed.helperScripts.isEmpty)
        #expect(parsed.alternateGreetings == card.alternateGreetings)
        var corrupt = png
        corrupt[corrupt.endIndex - 1] ^= 1
        #expect(throws: DecodingError.self) { try StoryTavernCardParser.parse(data: corrupt) }
        #expect(throws: DecodingError.self) { try StoryTavernCardParser.parse(data: png.dropLast(1)) }
        #expect(throws: DecodingError.self) { try StoryTavernCardParser.parse(data: png + Data([0])) }
    }

    @Test func pairedMetadataLargeCardRetainsAllScriptsBookRulesAndAlternativeOpening() async throws {
        let root = location()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = StoryCharacterCardArchive(root: root)
        let scripts: [Object] = (0..<12).map { index in
            ["type": "script", "enabled": true, "id": "s\(index)", "name": "entry\(index)",
             "content": "void '\(index)';" + String(repeating: "合成🌱", count: 16_000)]
        }
        let rules: [Object] = (0..<13).map { index in
            ["id": "r\(index)", "scriptName": "r\(index)", "findRegex": "/text/g", "replaceString": "",
             "placement": [2], "markdownOnly": true, "disabled": false]
        }
        let rows: [Object] = (0..<121).map { index in
            ["id": index, "content": "entry \(index)", "keys": ["test"], "enabled": index < 85]
        }
        let ext: Object = ["tavern_helper": ["scripts": scripts], "regex_scripts": rules]
        let body: Object = ["name": "合成", "first_mes": "", "alternate_greetings": ["另一个开场"],
                            "character_book": ["entries": rows], "extensions": ext]
        let json = try JSONSerialization.data(withJSONObject: ["spec": "chara_card_v3", "data": body] as Object)
        let png = try StoryCharacterCardPNG.embedding(json, version: "V3", in: EPUBTestSupport.pngData())
        #expect(png.count > 4 * 1024 * 1024)
        let picked = root.appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: picked) }
        try png.write(to: picked)
        let card = try await archive.importCard(at: picked)
        let id = try #require(card.sourceID)
        let pack = try await archive.inspectPack(cardID: id, html: html(payload))
        #expect(pack.counts.scripts == 12 && pack.counts.activeScripts == 12)
        #expect(pack.counts.entries == 121 && pack.counts.activeEntries == 85)
        #expect(pack.counts.regexes == 13 && pack.counts.activeRegexes == 13)
        #expect(pack.counts.alternates == 1 && card.sessionOpening == "另一个开场")
        let output = try await archive.exportEditedCard(card.fields, includingHelperData: true, includingPNG: true)
        let reparsed = try StoryTavernCardParser.parse(data: output.fileData)
        #expect(Pack.Counts(reparsed) == pack.counts)
        #expect(reparsed.helperScripts.last?.content == card.helperScripts.last?.content)
        #expect(reparsed.fields.enabledHelperScripts.isEmpty)
    }
}
