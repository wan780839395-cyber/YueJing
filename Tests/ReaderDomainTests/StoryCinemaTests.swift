import Foundation
import Testing
@testable import ReaderDomain

struct StoryCinemaTests {
    private static let tiny = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNw7V0FAAKXAX0eZH16AAAAAElFTkSuQmCC"

    private actor Counter {
        private var calls = 0
        func increment() { calls += 1 }
        func total() -> Int { calls }
    }

    @Test func directImageSelectionProtectsProseAndIgnoresMarkupAndReasoning() throws {
        let moments = StoryCinemaMoments(anchor: 1, paragraphs: ["黎明", "日出", "日落"])
        #expect(moments.adjacent(to: 0) == -1)
        #expect(moments.adjacent(to: -1) == 0)
        #expect(moments.position(at: 1) == 2 && moments.position(at: -2) == nil)
        #expect(moments.position(at: .max) == nil)
        #expect(StoryCinemaMoments(anchor: 0, paragraphs: ["暮色"]).adjacent(to: 0) == nil)
        let first = "潮声打湿窗纸。"
        let second = "雨停，青石路上只剩一盏灯。"
        let source = "<thinking>隐藏内容</thinking><game>\(first)\n\(second)</game><script>未授权面板</script>"
        let plan = try #require(try StoryIllustrationDirector.plan(source, limit: 2))
        let local = try plan.directImage(pace: .sequence)
        #expect(local.prompts == [first, second])
        #expect(local.belongs(to: source))
        #expect(!local.belongs(to: first + second))
        #expect(StoryInlineImageGuidance.historyText(local.text) == source)
        let images = StoryImageTagParser.split(local.text).compactMap { segment -> String? in
            guard case .imagePrompt(let text) = segment else { return nil }
            return text
        }
        #expect(images == [first, second])
        let owned = first + "\n[img: \(first)]\n"
        #expect(StoryInlineImageGuidance.historyText(owned) == owned)
        let edited = "已改写。\n" + StoryInlineImageGuidance.directTag(for: first) + "\n"
        #expect(StoryInlineImageGuidance.historyText(edited) == edited)
        let formatted = "<game>她望向<b>旧桥</b>，伸手提起灯。</game>"
        let inline = try #require(try StoryIllustrationDirector.plan(formatted, limit: 2))
        let single = try inline.directImage(pace: .sequence)
        #expect(single.text.contains("她望向<b>旧桥</b>，伸手提起灯。\n[img:"))
        #expect(StoryInlineImageGuidance.historyText(single.text) == formatted)
        #expect(try StoryIllustrationDirector.plan("<game>她望向<b>旧桥</b></game>", limit: 1) == nil)
        let newline = try #require(try StoryIllustrationDirector.plan("<game>她望向<b>旧桥</b>\n夜灯亮了。</game>", limit: 2))
        #expect(try newline.directImage(pace: .sequence).prompts == ["夜灯亮了。"])
        let adjacent = try #require(try StoryIllustrationDirector.plan("<game>暮色。</game><game>夜灯亮了。</game>", limit: 2))
        #expect(try adjacent.directImage(pace: .sequence).prompts == ["夜灯亮了。"])
        #expect(adjacent.paragraphs.map(\.paragraph) == [1])
        let professional = try adjacent.applying(#"[{"paragraph":1,"prompt":"Lamp light"}]"#)
        #expect(professional.text.contains("夜灯亮了。\n[img: Lamp light]"))
        #expect(try plan.directImage(pace: .highlights).prompts == [second])
        #expect(try StoryIllustrationDirector.plan(local.text, limit: 2) == nil)
        #expect(try StoryIllustrationDirector.plan("<thinking>还没结束", limit: 1) == nil)
        #expect(try StoryIllustrationDirector.plan("<summary>只剩场记</summary>", limit: 1) == nil)
        let ledger = "<场记>\n未公开的约定\n</场记>\n<小总结>\n密语\n</小总结>\n<_记事-1 类型=\"私密\">\n下一幕\n</_记事-1>"
        let mixed = first + "\n" + ledger + "\n" + second
        let withoutLedger = try #require(try StoryIllustrationDirector.plan(mixed, limit: 2))
        #expect(withoutLedger.paragraphs.map(\.text) == [first, second])
        let direct = try withoutLedger.directImage(pace: .sequence)
        #expect(direct.prompts == [first, second])
        #expect(StoryInlineImageGuidance.historyText(direct.text) == mixed)
        #expect(try StoryIllustrationDirector.plan(ledger, limit: 2) == nil)
        #expect(try StoryIllustrationDirector.plan("<场记>\n尚未闭合", limit: 2) == nil)
    }

    @Test func directModeLeavesNarrationModelAloneAndRespectsOwner() throws {
        var session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "渡口", roleKind: .original,
                                   roleName: "舟子", premise: "", opening: "夜航", presetID: nil, createdAt: Date())
        let url = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let config = StoryModelConfiguration(endpoint: url, model: "fixture")
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .directImage
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "看向岸边",
                                                       configuration: config, tavern: tavern)
        #expect(draft.permitsIllustrationDirector)
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set("directImage", forKey: StoryInlineImageGuidance.modeKey)
        #expect(StoryIllustrationDirector.skipReason(for: draft, defaults: defaults) == nil)
        defaults.set("directorAPI", forKey: StoryInlineImageGuidance.modeKey)
        #expect(StoryIllustrationDirector.skipReason(for: draft, defaults: defaults) != nil)
        try StoryIllustrationDirector.validateRoute(config, current: config, automatic: false)
        #expect(throws: StoryModelVaultError.self) {
            try StoryIllustrationDirector.validateRoute(config, current: config, automatic: true)
        }
        var approved = config
        approved.directStorySend = true
        try StoryIllustrationDirector.validateRoute(approved, current: approved, automatic: true)
        var changedScope = approved
        changedScope.credentialScope = .directorSummary
        #expect(throws: StoryModelVaultError.self) {
            try StoryIllustrationDirector.validateRoute(approved, current: changedScope, automatic: true)
        }
        #expect(!draft.messages.contains { $0.content.contains("[img:") || $0.content.contains("directing a continuous film") })
        #expect(StoryInlineImageGuidance.Mode.directImage.usesPostProcessing)
        #expect(!StoryInlineImageGuidance.Mode.inline.usesPostProcessing)
        session.profile = StoryTavernCard(name: "灯师", description: "", personality: "", scenario: "", firstMessage: "",
                                          mesExample: "", worldBookEntries: [], systemPrompt: "Provide [img: card-owned].").sessionProfile
        let owned = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "推门",
                                                       configuration: config, tavern: tavern)
        #expect(!owned.permitsIllustrationDirector)
        #expect(owned.messages.contains { $0.content.contains("[img: card-owned]") })
    }

    @Test func directorContextReadsOnlyPriorAudibleRepliesAndSkipsPlayerLines() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let cast = StoryCast(playerName: "舟子", characterName: "说书人")
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "舟子", premise: "",
                                                          profile: cast.applying(to: .init()), title: "渡口")
        let speaker = try #require(session.speakerID)
        let lines: [(StoryMessageKind, String)] = [
            (.assistant, "远处风声"), (.narrator, "渡口落雪"), (.assistant, "未听见的约定"),
            (.ooc, "场外信息"), (.assistant, "只有转述"), (.user, "看向对岸"), (.assistant, "后来的事")
        ]
        var tip: StoryTurn?
        for (kind, text) in lines {
            tip = try await fixture.service.writeStoryMessage(text, kind: kind, session: session, after: tip)
        }
        var hearing = try await fixture.service.storyHearingPlan(for: session)
        let hidden = try #require(hearing.lines.first { $0.turn.sequence == 3 })
        let reported = try #require(hearing.lines.first { $0.turn.sequence == 5 })
        hearing.setHearing(.absent, for: speaker, at: hidden)
        hearing.setHearing(.report("闻说船已离岸"), for: speaker, at: reported)
        _ = try await fixture.service.saveStoryHearing(hearing)
        let previous = try await fixture.store.storyIllustrationContext(session: session, before: 7, includeFacts: true)
        #expect(previous.history.map(\.sequence) == [2, 5])
        #expect(previous.firstRestricted == 3)
        #expect(previous.history.first?.narration == "渡口落雪")
        #expect(previous.history.last?.narration == "【转述，非亲历】闻说船已离岸")
        let earlier = try await fixture.store.storyIllustrationContext(session: session, before: 3, includeFacts: true)
        #expect(earlier.history.map(\.sequence) == [1, 2] && earlier.firstRestricted == nil)
        let withheld = try await fixture.store.storyIllustrationContext(session: session, before: 7, includeFacts: false)
        #expect(withheld.history.isEmpty && withheld.firstRestricted == 3)
    }

    @Test func cinemaRulesKeepTagAndDirectorProtocolsIndependent() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var settings = StoryCinemaSettings()
        defaults.set(4, forKey: StoryInlineImageGuidance.countKey)
        settings.pace = .highlights
        settings[.camera] = .init(.camera, optionID: "wide")
        settings[.lighting] = .init(.lighting, optionID: "custom", note: "灯火倒映水面")
        settings[.scene].note = "码头俯瞰街巷"
        try settings.save(defaults: defaults)
        let inline = StoryInlineImageGuidance.formatGuidance(defaults: defaults)
        let professional = StoryIllustrationDirector.systemInstruction(cinema: settings, limit: 1, defaults: defaults)
        #expect(inline.contains("[img: 英文画面描述]") && inline.contains("1 到 1"))
        #expect(inline.contains("灯火倒映水面") && !inline.contains("码头俯瞰街巷"))
        #expect(professional.contains("码头俯瞰街巷") && professional.contains("JSON array"))
        #expect(!professional.contains("[img:") && !inline.contains("JSON array"))
        for forbidden in ["f/1.4", "torso angle", "one or two named", "place the focal face on a third"] {
            #expect(!professional.contains(forbidden) && !StoryInlineImageGuidance.instruction.contains(forbidden))
        }
        settings.ratio = .adaptive
        #expect(settings.imageSize(for: "灯", action: .redraw, fallback: "1024x1024") == "1536x1024")
        settings[.camera].optionID = "adaptive"
        #expect(settings.imageSize(for: "灯直入云霄", action: .redraw, fallback: "1024x1024") == "1024x1536")
        #expect(settings.imageSize(for: "云层", action: .redraw, fallback: "1024x1024") == "1024x1024")
        settings[.camera].enabled = false
        settings.ratio = .landscape
        #expect(settings.imageSize == nil)
        #expect(!settings.direction().contains("distant viewpoint"))
        #expect(settings.direction().contains("灯火倒映水面"))
        #expect(settings.direction().contains("unaware of the camera"))
    }

    @Test func cinemaPresetTransfersSelectedRulesWithoutChangingPermissionsOrOverwritingStyles() throws {
        let a = UUID().uuidString, b = UUID().uuidString
        let source = try #require(UserDefaults(suiteName: a))
        let target = try #require(UserDefaults(suiteName: b))
        defer { source.removePersistentDomain(forName: a); target.removePersistentDomain(forName: b) }
        var settings = StoryCinemaSettings()
        settings.ratio = .portrait
        settings[.camera].optionID = "high"
        settings[.lighting].note = "Do not export this light"
        try settings.save(defaults: source)
        let shared = StoryImageStylePreset(id: "local-id", name: "静夜", subtitle: "不染", promptTokens: "indigo")
        StoryImageStyleStore.saveCustomPreset(shared, defaults: source)
        StoryImageStyleStore.selectStyle(id: shared.id, defaults: source)
        let local = StoryImageStylePreset(id: shared.id, name: "日出", subtitle: "清晨", promptTokens: "gold")
        StoryImageStyleStore.saveCustomPreset(local, defaults: target)
        StoryImageStyleStore.selectStyle(id: local.id, defaults: target)
        StoryInlineImageGuidance.setSendReferenceImages(false, defaults: target)
        StoryInlineImageGuidance.setAutoIllustrate(false, defaults: target)
        target.set("off", forKey: StoryInlineImageGuidance.modeKey)
        source.set("private-key", forKey: "private.provider.fixture")
        let package = try StoryCinemaPreset.export([.camera, .art], defaults: source)
        let json = String(decoding: package, as: UTF8.self)
        #expect(!json.contains("private-key") && !json.contains("Do not export this light"))
        #expect(try StoryCinemaPreset.decode(package).modules == [.camera, .art])
        let inspected = try StoryCinemaPreset.decode(package)
        try inspected.apply(including: [.camera], defaults: target)
        let imported = StoryCinemaSettings.load(defaults: target)
        #expect(imported.ratio == .portrait && imported[.camera].optionID == "high")
        #expect(StoryImageStyleStore.selectedPreset(defaults: target) == local)
        var withCustomArt = imported
        withCustomArt[.art].note = "Earlier local direction"
        try withCustomArt.save(defaults: target)
        try inspected.apply(including: [.camera], defaults: target)
        #expect(StoryCinemaSettings.load(defaults: target) == withCustomArt)
        try StoryCinemaPreset.apply(package, defaults: target)
        let complete = StoryCinemaSettings.load(defaults: target)
        #expect(complete == imported && complete[.art].note.isEmpty)
        let selected = StoryImageStyleStore.selectedPreset(defaults: target)
        try StoryCinemaPreset.apply(package, defaults: target)
        #expect(StoryCinemaSettings.load(defaults: target) == complete)
        #expect(StoryImageStyleStore.selectedPreset(defaults: target) == selected)
        #expect(StoryImageStyleStore.selectedPreset(defaults: target).promptTokens == "indigo")
        #expect(StoryImageStyleStore.customPresets(defaults: target).count == 2)
        #expect(StoryImageStyleStore.customPresets(defaults: target).contains(local))
        #expect(StoryInlineImageGuidance.mode(defaults: target) == .off)
        #expect(!StoryInlineImageGuidance.autoIllustrate(defaults: target))
        #expect(!StoryInlineImageGuidance.sendReferenceImages(defaults: target))
        let altered = Data(json.replacingOccurrences(of: "\"high\"", with: "\"unsupported\"").utf8)
        #expect(throws: StoryCinemaPreset.Failure.self) { try StoryCinemaPreset.apply(altered, defaults: target) }
        #expect(StoryCinemaSettings.load(defaults: target) == imported)
        #expect(StoryImageStyleStore.selectedPreset(defaults: target) == selected)
        let misplaced = Data(json.replacingOccurrences(of: "\"camera\"", with: "\"foreignModule\"").utf8)
        #expect(throws: StoryCinemaPreset.Failure.self) { try StoryCinemaPreset.apply(misplaced, defaults: target) }
        StoryImageStyleStore.selectStyle(id: "guofeng-ink", defaults: source)
        let raw = try StoryCinemaPreset.export([.art], defaults: source)
        let renamed = Data(String(decoding: raw, as: UTF8.self).replacingOccurrences(of: "国风仙侠水墨", with: "假称油画").utf8)
        let canonical = try StoryCinemaPreset.decode(renamed)
        #expect(canonical.summary(for: .art).contains("国风仙侠水墨"))
        try canonical.apply(including: [.art], defaults: target)
        #expect(StoryImageStyleStore.selectedPreset(defaults: target).name == "国风仙侠水墨")
        #expect(!StoryInlineImageGuidance.sendReferenceImages(defaults: target))
    }

    @Test func locationArchiveResolvesOnlyMentionedPlacesAndKeepsDatedBranchVersions() throws {
        let key = UUID().uuidString, original = UUID(), child = UUID()
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var courtyard = StoryCinemaLocation(name: "霜庭", aliases: ["旧院"], features: "墙角有青瓷水缸", turn: 2)
        StoryCinemaLocationStore.upsert(courtyard, sessionID: original, defaults: defaults)
        courtyard.features = "只剩瓷片"
        courtyard.turn = 7
        StoryCinemaLocationStore.upsert(courtyard, sessionID: original, defaults: defaults)
        StoryCinemaLocationStore.remove(courtyard, sessionID: original, at: 9, defaults: defaults)
        StoryCinemaLocationStore.clone(from: original, to: child, maxTurnIndex: 5, defaults: defaults)
        #expect(StoryCinemaLocationStore.load(sessionID: original, through: 1, defaults: defaults).isEmpty)
        #expect(StoryCinemaLocationStore.load(sessionID: original, through: 8, defaults: defaults).first?.features == "只剩瓷片")
        #expect(StoryCinemaLocationStore.load(sessionID: original, through: 9, defaults: defaults).isEmpty)
        let childSites = StoryCinemaLocationStore.load(sessionID: child, defaults: defaults)
        let style = StoryImageStyleStore.selectedPreset(defaults: defaults)
        let branch = StoryCinemaFrame(context: "月光", locations: childSites)
        let seen = try StoryCinemaShot.plan(base: "她走进旧院", retake: .init(), style: style, genre: .general,
                                             frame: branch, cinema: .init(), size: "1024x1024", defaults: defaults)
        let elsewhere = try StoryCinemaShot.plan(base: "她走上桥", retake: .init(), style: style, genre: .general,
                                                  frame: branch, cinema: .init(), size: "1024x1024", defaults: defaults)
        #expect(seen.prompt.contains("青瓷水缸") && !seen.prompt.contains("瓷片"))
        #expect(!elsewhere.prompt.contains("青瓷水缸"))
        StoryCinemaLocationStore.clear(sessionID: child, defaults: defaults)
        #expect(StoryCinemaLocationStore.load(sessionID: child, through: 5, defaults: defaults).isEmpty)
    }

    @Test func locationEditsFollowSavedTurnsAcrossRewindsAndAlternateReplies() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"访客","character_name":"守门人"}
        {"name":"守门人","is_user":false,"mes":"铁门倒了。","swipe_id":0,"swipes":["铁门倒了。","铁门依旧。"]}
        """#.utf8))
        let room = try await f.store.importStoryChat(source, title: "霜庭")
        let id = room.id
        defer { StoryCinemaLocationStore.clear(sessionID: id) }
        let original = try #require(try await f.store.storyTurns(sessionID: id).first)
        let initial = try await f.store.cinemaLocations(sessionID: id)
        #expect(initial.turn == 1 && StoryContinuityLedgerStore.loadStateAnchor(sessionID: id).effectiveTurnIndex == 0)
        let gate = StoryCinemaLocation(name: "霜庭", features: "铁门", turn: 0)
        try await f.store.saveCinemaLocation(gate, in: initial)
        let ruins = StoryCinemaLocation(id: gate.id, name: gate.name, features: "断墙", turn: initial.turn)
        let intact = try await f.store.cinemaLocations(sessionID: id)
        try await f.store.saveCinemaLocation(ruins, in: intact)
        let alternate = try await f.service.selectStoryReply(1, sessionID: id, expected: original)
        let other = try await f.store.cinemaLocations(sessionID: id)
        #expect(other.turn == initial.turn && other.locations == [gate])
        // The same turn number, place ID and old description do not make a
        // suspended edit valid after a swipe.
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.store.saveCinemaLocation(ruins, in: intact)
        }
        try await f.store.saveCinemaLocation(gate, in: other, removing: true)
        #expect(StoryCinemaLocationStore.load(sessionID: id).isEmpty)
        let restored = try await f.service.selectStoryReply(0, sessionID: id, expected: alternate)
        #expect(StoryCinemaLocationStore.load(sessionID: id) == [ruins])
        #expect(StoryCinemaLocationStore.load(sessionID: id, through: 0) == [gate])
        let removed = try await f.service.selectStoryReply(1, sessionID: id, expected: restored)
        #expect(StoryCinemaLocationStore.load(sessionID: id).isEmpty)
        #expect(StoryCinemaLocationStore.load(sessionID: id, through: 0) == [gate])
        let first = try await f.service.selectStoryReply(0, sessionID: id, expected: removed)
        let session = try await f.store.storyCastSnapshot(id)
        let second = try await f.service.writeStoryMessage("拆去断墙。", kind: .assistant, session: session, after: first)
        let latest = try await f.store.cinemaLocations(sessionID: id)
        #expect(latest.turn == second.sequence)
        try await f.store.saveCinemaLocation(ruins, in: latest, removing: true)
        #expect(StoryCinemaLocationStore.load(sessionID: id, through: 1) == [ruins])
        #expect(StoryCinemaLocationStore.load(sessionID: id, through: 2).isEmpty)
        let fork = try await f.service.forkStory(sessionID: id, after: 1, expectedCount: 2)
        #expect(StoryCinemaLocationStore.load(sessionID: fork.id) == [ruins])
        _ = try await f.service.popLastStoryTurn(sessionID: id, expectedCount: 2)
        _ = try await f.service.writeStoryMessage("为断墙添灯。", kind: .assistant, session: session, after: first)
        let reopened = try LibraryStore(root: f.managed)
        let fresh = try await reopened.cinemaLocations(sessionID: id)
        #expect(fresh.turn == 2 && fresh.locations == [ruins])
        #expect(StoryCinemaLocationStore.load(sessionID: id, through: 0) == [gate])
        try await f.store.deleteStorySession(id: fork.id)
        try await f.store.deleteStorySession(id: id)
    }

    @Test func cinemaShotUsesCurrentHairAndOneMatchingFaceInActualImageRequest() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let image = try #require(Data(base64Encoded: Self.tiny))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try image.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        var subject = StoryCharacterVisualSheet(name: "沈禾", appearanceTokens: "黑发", referenceImagePath: path.path)
        subject.aliases = ["小禾"]
        subject.dossier.gender = "女性"
        subject.dossier[.hairColor] = "白发"
        let absent = StoryCharacterVisualSheet(name: "林衣", isProtagonist: true, appearanceTokens: "蓝发")
        let frame = StoryCinemaFrame(sheets: [absent, subject], context: "寒雨，渡口")
        var cinema = StoryCinemaSettings()
        cinema.ratio = .landscape
        let retake = StoryCinemaRetake(action: .wider)
        let base = "沈禾黑发，独自看向船头。"
        let chosen = try StoryCinemaShot.plan(base: base, retake: retake, style: .builtInPresets[0], genre: .general,
                                               frame: frame, cinema: cinema, size: "1024x1024", defaults: defaults)
        #expect(chosen.paths == [path.path])
        #expect(chosen.labels == [StoryCinemaReferencePurpose.identity.label(for: subject.name)])
        let substitute = StoryCinemaReference(purpose: .identity, subject: "小禾", data: image)
        let corrected = try StoryCinemaShot.plan(base: base, retake: .init(action: .correctIdentity, references: [substitute]),
                                                  style: .builtInPresets[0], genre: .general, frame: frame,
                                                  cinema: cinema, size: "1024x1024", defaults: defaults)
        #expect(corrected.paths.isEmpty && corrected.labels == chosen.labels)
        let count = Counter()
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let rendered = try await StoryCinemaShot.submit(chosen, base: base, retake: retake,
            configuration: .init(endpoint: endpoint, model: "test"), automatic: false, sessionID: UUID(), turn: 7,
            preflight: {}, fetch: { request in
                await count.increment()
                let body = try #require(request.httpBody)
                let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let prompt = try #require(payload["prompt"] as? String)
                #expect(prompt.contains("白发") && !prompt.contains("黑发"))
                #expect(prompt.contains("女性") && prompt.contains("渡口") && !prompt.contains("林衣"))
                #expect(prompt.contains("Identity only") && prompt.contains("Pull back"))
                #expect(payload["size"] as? String == "1536x1024")
                let attached = try #require(payload["reference_images"] as? [String])
                #expect(attached.count == 1 && attached.first?.hasSuffix(Self.tiny) == true)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
            })
        #expect(await count.total() == 1)
        #expect(rendered.take.receipt.sent == 1 && rendered.take.receipt.accepted)
        #expect(rendered.prompt.contains("Reference #1") && rendered.basePrompt == base)
        #expect(rendered.imageData == Data([0, 255, 1]))
    }

    @Test func referenceGateBlocksPreviousSceneNewBodyAndUnrequestedEdits() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        StoryInlineImageGuidance.setBatchMode(.sequential, defaults: defaults)
        defaults.set(true, forKey: StoryInlineImageGuidance.reuseSceneReferenceKey)
        var actor = StoryCharacterVisualSheet(name: "沈禾", appearanceTokens: "银发", referenceImagePath: "/unused/old.png")
        actor.bodyIdentity = UUID()
        let frame = StoryCinemaFrame(sheets: [actor])
        func plan(_ retake: StoryCinemaRetake, with subject: Bool = true) throws -> StoryCinemaShot.Plan {
            try StoryCinemaShot.plan(base: "沈禾抬头。", retake: retake, style: .builtInPresets[0], genre: .general,
                                     frame: subject ? frame : .init(), cinema: .init(), size: "1024x1024",
                                     priorSetting: "previous", editBase: "same-image", defaults: defaults)
        }
        #expect(try plan(.init()).paths.isEmpty)
        #expect(try plan(.init(action: .correctIdentity), with: false).paths.isEmpty)
        #expect(try plan(.init(), with: false).paths == ["previous"])
        #expect(try plan(.init(action: .edit, detail: "修一下窗框")).paths == ["same-image"])
        #expect(try plan(.init(textOnly: true), with: false).paths.isEmpty)
        StoryInlineImageGuidance.setSendReferenceImages(false, defaults: defaults)
        #expect(try plan(.init(), with: false).paths.isEmpty)
        #expect(throws: StoryCinemaIssue.missingBase) { try plan(.init(action: .edit)) }
        let explicit = StoryCinemaReference(purpose: .prop, subject: "纸鹤", data: Data([1]))
        #expect(throws: StoryCinemaIssue.disabledReferences) { try plan(.init(references: [explicit])) }
    }

    @Test func eachManualReferenceHasItsOwnOrderAndPurposeOnChatWire() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let supplied = StoryCinemaReferencePurpose.allCases.enumerated().map { i, purpose in
            StoryCinemaReference(purpose: purpose, subject: "本幕\(i)", data: Data([UInt8(i + 1)]))
        }
        let retake = StoryCinemaRetake(action: .custom, detail: "保留余晖", references: supplied)
        let style = try #require(StoryImageStylePreset.builtInPresets.first { $0.id == "style-reference" })
        let chosen = try StoryCinemaShot.plan(base: "渡船", retake: retake, style: style, genre: .general,
                                               frame: .init(), cinema: .init(), size: "1024x1024", defaults: defaults)
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let rendered = try await StoryCinemaShot.submit(chosen, base: "渡船", retake: retake,
            configuration: .init(endpoint: endpoint, model: "test"), automatic: false, sessionID: nil, turn: nil,
            preflight: {}, fetch: { request in
                let body = try #require(request.httpBody)
                let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let messages = try #require(payload["messages"] as? [[String: Any]])
                let parts = try #require(messages.first?["content"] as? [[String: Any]])
                try #require(parts.count == 1 + 2 * supplied.count)
                for (i, ref) in supplied.enumerated() {
                    let label = try #require(parts[i * 2 + 1]["text"] as? String)
                    let image = try #require(parts[i * 2 + 2]["image_url"] as? [String: String])
                    #expect(label.contains(ref.purpose.label(for: ref.subject)))
                    #expect(image["url"]?.hasSuffix(ref.data.base64EncodedString()) == true)
                }
                return Data(#"{"choices":[{"message":{"images":[{"b64_json":"AP8B"}]}}]}"#.utf8)
            })
        #expect(rendered.take.receipt.sent == supplied.count && rendered.take.labels.count == supplied.count)
        #expect(throws: StoryCinemaIssue.missingStyle) {
            try StoryCinemaShot.plan(base: "渡船", retake: .init(), style: style, genre: .general,
                                     frame: .init(), cinema: .init(), size: "1024x1024", defaults: defaults)
        }
    }

    @Test func replacingAnEmptySceneBeforeAdmissionCancelsTheOldImageWithoutSendingIt() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "舟子",
                                                          premise: "", title: "渡口")
        let row = try await fixture.service.writeStoryMessage("渡口。\n[img: empty bridge]", kind: .assistant,
                                                              session: session, after: nil)
        let source = StoryIllustrationSource(turn: row)
        let store = fixture.store
        #expect(try await store.isCurrentIllustrationSource(source, sessionID: session.id))
        #expect(try await store.isCurrentIllustrationSource(source, sessionID: UUID()) == false)
        let base = "empty bridge"
        let plan = try StoryCinemaShot.plan(base: base, retake: .init(), style: .builtInPresets[0], genre: .general,
                                             frame: .init(), cinema: .init(), size: "1024x1024")
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let count = Counter()
        try await store.updateStoryTurnNarration(sessionID: session.id, turnID: row.id, narration: "城墙。\n[img: empty bridge]")
        let scene = StoryIllustrationScene(source: source, slot: "first", originalPrompt: base, imageIndex: 0)
        #expect(plan.paths.isEmpty)
        await #expect(throws: StoryCinemaIssue.stale) {
            try await StoryCinemaShot.render(sessionID: session.id, scene: scene, base: base, style: .builtInPresets[0],
                                             genre: .general, retake: .init(), configuration: .init(endpoint: endpoint, model: "test"),
                                             automatic: false, store: store, fetch: { _ in
                await count.increment()
                throw StoryModelTransportError.http(422)
            })
        }
        #expect(await count.total() == 0)
    }

    @Test func staleStyleGuideNeverSentWithALaterReply() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "舟子", premise: "", title: "渡口")
        let store = f.store, id = room.id
        typealias Archive = StoryImageGalleryArchive
        defer { try? Archive.clear(sessionID: id) }
        let first = try await f.service.writeStoryMessage("雨。\n[img: rain]", kind: .assistant, session: room, after: nil)
        let guide = StoryIllustrationScene(source: .init(turn: first), slot: "rain", originalPrompt: "rain", imageIndex: 0)
        let pixels = try #require(Data(base64Encoded: Self.tiny))
        let images = try Archive.append(sessionID: id, scene: guide, prompt: "rain", basePrompt: "rain",
                                        styleID: "default", image: pixels)
        let selected = try #require(images.first)
        _ = try Archive.chooseStyleReference(selected.id, sessionID: id)
        let second = try await f.service.writeStoryMessage("钟声。\n[img: bell]", kind: .assistant, session: room, after: first)
        let scene = StoryIllustrationScene(source: .init(turn: second), slot: "bell", originalPrompt: "bell", imageIndex: 0)
        let style = try #require(StoryImageStylePreset.builtInPresets.first { $0.id == "style-reference" })
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let config = StoryImageModelConfiguration(endpoint: endpoint, model: "test")
        let count = Counter()
        let send: StoryImageGenerator.Fetch = { request in
            await count.increment()
            let data = try #require(request.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let attached = try #require(json["reference_images"] as? [String])
            #expect(attached.count == 1 && attached.first?.hasSuffix(Self.tiny) == true)
            return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
        }
        let valid = try await StoryCinemaShot.render(sessionID: id, scene: scene, base: "bell", style: style,
            genre: .general, retake: .init(), configuration: config, automatic: false, store: store, fetch: send)
        #expect(valid.take.receipt.sent == 1 && valid.take.receipt.accepted)
        try await store.updateStoryTurnNarration(sessionID: id, turnID: first.id, narration: "晴。\n[img: sun]")
        #expect(try await store.isCurrentIllustrationSource(.init(turn: second), sessionID: id))
        #expect(try Archive.styleReferencePathAndSource(for: scene, sessionID: id)?.source == guide.source)
        await #expect(throws: StoryCinemaIssue.staleStyle) {
            try await StoryCinemaShot.render(sessionID: id, scene: scene, base: "bell", style: style,
                genre: .general, retake: .init(), configuration: config, automatic: false, store: store, fetch: send)
        }
        #expect(await count.total() == 1)
        try await f.store.deleteStorySession(id: id)
    }

    @Test func staleTakeSendsNothingAndARejectedReferenceIsNeverSilentlyReplayed() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let take = StoryCinemaRetake(references: [.init(purpose: .composition, data: Data([1]))])
        let plan = try StoryCinemaShot.plan(base: "桥", retake: take, style: .builtInPresets[0], genre: .general,
                                             frame: .init(), cinema: .init(), size: "1024x1024", defaults: defaults)
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let config = StoryImageModelConfiguration(endpoint: endpoint, model: "test")
        let count = Counter()
        let rejected: StoryImageGenerator.Fetch = { _ in
            await count.increment()
            throw StoryModelTransportError.http(422)
        }
        await #expect(throws: StoryCinemaIssue.stale) {
            try await StoryCinemaShot.submit(plan, base: "桥", retake: take, configuration: config, automatic: false,
                                             sessionID: nil, turn: 2, preflight: { throw StoryCinemaIssue.stale }, fetch: rejected)
        }
        #expect(await count.total() == 0)
        await #expect(throws: StoryPortraitIssue.self) {
            try await StoryCinemaShot.submit(plan, base: "桥", retake: take, configuration: config, automatic: false,
                                             sessionID: nil, turn: 2, preflight: {}, fetch: rejected)
        }
        #expect(await count.total() == 1)
    }

    @Test func imageOrdinalsAndTakeReceiptsSurviveGalleryForkAndVersionSwitch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = UUID(), child = UUID()
        typealias Archive = StoryImageGalleryArchive
        let prose = "窗内[img: 雨][img: 雨]窗外[img: 雨]"
        let parts = StoryImageTagParser.split(prose)
        #expect(StoryIllustrationScene.ordinals(for: parts) == [1: 0, 2: 1, 4: 2])
        let origin = StoryIllustrationSource(turn: .init(id: UUID(), sequence: 7, action: "望", narration: prose))
        let scene = StoryIllustrationScene(source: origin, slot: "0-text-4", originalPrompt: "雨", imageIndex: 2)
        let old = StoryIllustrationScene(source: origin, slot: scene.slot, originalPrompt: "雨")
        #expect(old.key == scene.key)
        let order = StoryShotOrder(text: prose, segments: parts)
        #expect(order.ordinal(proposed: nil, slot: old.slot, original: "雨") == 2)
        #expect(order.ordinal(proposed: nil, slot: "unknown", original: "雨") == nil)
        #expect(order.ordinal(proposed: 0, slot: old.slot, original: "晴") == nil)
        let one = try Archive.append(sessionID: source, scene: old, prompt: "原", basePrompt: "雨", styleID: "default",
                                     image: Data([1]), root: root)
        let previous = try #require(one.first)
        let receipt = StoryImageReferenceReceipt(requested: 1, sent: 1, accepted: true, rejectedStatus: nil)
        let take = StoryCinemaTake(action: .moment, offset: -1, labels: ["构图"], receipt: receipt, size: "1536x1024")
        let two = try Archive.append(sessionID: source, scene: scene, prompt: "新", basePrompt: "旧窗", styleID: "default",
                                     image: Data([2]), previousID: previous.id, root: root, take: take)
        #expect(two.first?.previousImageID == previous.id)
        _ = try Archive.select(previous.id, sessionID: source, root: root)
        let newest = try #require(two.first)
        let marked = try Archive.chooseStyleReference(newest.id, sessionID: source, root: root)
        #expect(marked.first(where: \.isSelected)?.id == previous.id)
        let earlier = StoryIllustrationScene(source: origin, slot: "0-text-1", originalPrompt: "雨", imageIndex: 0)
        #expect(try Archive.styleReferencePath(for: earlier, sessionID: source, root: root) == nil)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: source, targetOffset: -2, root: root) == nil)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: source, root: root) != nil)
        try Archive.fork(from: source, to: child, through: 7, root: root)
        let fork = try Archive.records(sessionID: child, root: root)
        #expect(fork.count == 2 && fork.first(where: \.isSelected)?.take == nil)
        let copy = try #require(fork.first { $0.take != nil })
        #expect(copy.scene?.imageIndex == 2 && copy.take == take && copy.styleReference == true)
        _ = try Archive.chooseStyleReference(nil, sessionID: child, root: root)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: child, root: root) == nil)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: source, root: root) != nil)
        #expect(try Data(contentsOf: Archive.imageURL(for: copy, root: root)) == Data([2]))
        _ = try Archive.select(copy.id, sessionID: child, root: root)
        #expect(try Archive.records(sessionID: source, root: root).first(where: \.isSelected)?.id == previous.id)
    }
}
