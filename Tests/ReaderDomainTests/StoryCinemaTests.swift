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

    @Test func directOpeningSendsVisibleSceneAndOneIdentityWithNoTextRequest() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("directImage", forKey: StoryInlineImageGuidance.modeKey)
        #expect(StoryCinemaScope.load(defaults: defaults) == .scene)
        let clothes = "沈知微只是普通学子，身着青衫，腰间未佩内门紫金腰牌。"
        let gesture = "顾临皱眉，收指，斜睨沈知微。"
        let mockery = "顾临讥讽道：“你手里那破糖纸也值得护着？”"
        let instant = "“我要替师妹捡东西！”"
        let source = [
            "<think_nya>不可见的想法</think_nya>", "<game>", clothes,
            "<script>window.privateState = 77</script>", "<summary>幕末机密</summary>",
            gesture, mockery, instant, "随后院门打开。", "</game>"
        ].joined(separator: "\n")
        let picker = try #require(try StoryIllustrationDirector.plan(source, limit: 1))
        let marked = try picker.directImage(pace: .highlights)
        #expect(marked.prompts == [instant])
        #expect(StoryInlineImageGuidance.historyText(marked.text) == source)
        let cast = StoryCast(playerName: "沈知微", characterName: "顾临", isPureTavern: false)
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "沈知微", premise: "",
            profile: cast.applying(to: .init()), customOpening: marked.text, title: "山门")
        let opening = try #require(session.displayOpening)
        let origin = StoryIllustrationSource(opening: opening)
        let shot = StoryIllustrationScene(source: origin, slot: "0-text-1", originalPrompt: instant, imageIndex: 0)
        let loaded = try await fixture.store.directCinemaPage(sessionID: session.id, source: origin)
        let page = try #require(loaded)
        let display = StoryCinemaDisplay(sessionID: session.id, pipeline: .init(), turns: [])
        let direct = try #require(try StoryDirectCinema.resolve(page: page, display: display, scene: shot, base: instant,
                                                              scope: StoryCinemaScope.load(defaults: defaults)))
        let image = try #require(Data(base64Encoded: Self.tiny))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try image.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        var student = StoryCharacterVisualSheet(name: "沈知微", isProtagonist: true,
                                               appearanceTokens: "杏眼，身穿华丽白袍，腰间佩有内门紫金腰牌",
                                               outfitTokens: "绣金锦衣", referenceImagePath: path.path)
        student.dossier.gender = "女性"
        student.dossier.privateNotes = "档案私密备注"
        let speaker = StoryCharacterVisualSheet(name: "顾临", appearanceTokens: "长眉")
        let offstage = StoryCharacterVisualSheet(name: "苏荷", aliases: ["师妹"], appearanceTokens: "翠发")
        let frame = StoryCinemaFrame(sheets: [student, speaker, offstage])
        let old = try StoryCinemaShot.plan(base: instant, retake: .init(), style: .builtInPresets[0], genre: .general,
                                           frame: frame, cinema: .init(), size: "1024x1024", defaults: defaults)
        #expect(!old.prompt.contains(clothes) && !old.prompt.contains(gesture))
        let plan = try StoryCinemaShot.plan(base: instant, retake: .init(), style: .builtInPresets[0], genre: .general,
                                            frame: frame, cinema: .init(), size: "1024x1024", direct: direct, defaults: defaults)
        #expect(plan.paths == [path.path])
        #expect(plan.labels == [StoryCinemaReferencePurpose.identity.label(for: student.name)])
        let count = Counter()
        let url = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let expectedEditsURL = try #require(URL(string: "https://fixture.invalid/v1/images/edits"))
        let expectedBytes = try #require(Data(base64Encoded: Self.tiny))
        let render = try await StoryCinemaShot.submit(plan, base: instant, retake: .init(),
            configuration: .init(endpoint: url, model: "fixture"), automatic: false, sessionID: session.id, turn: 0,
            preflight: {}, fetch: { request in
                await count.increment()
                #expect(request.url == expectedEditsURL && request.value(forHTTPHeaderField: "Authorization") == nil)
                let parsed = try StoryMultipartRequestParser.parse(request)
                let prompt = try #require(parsed.fields["prompt"])
                for line in [clothes, gesture, mockery, instant, "嘲称不作定名", "意图不作已发生的动作", "不合并", "女性", "杏眼"] {
                    #expect(prompt.contains(line))
                }
                #expect(prompt.components(separatedBy: "糖纸").count == 2)
                #expect(prompt.components(separatedBy: "紫金腰牌").count == 2)
                #expect(!prompt.contains("华丽") && !prompt.contains("绣金锦衣"))
                for hidden in ["捡起糖纸", "师妹捡起", "华丽白袍", "苏荷", "翠发", "随后", "机密", "不可见", "privateState", "私密备注", "阅境直绘"] {
                    #expect(!prompt.contains(hidden))
                }
                #expect(parsed.images == [expectedBytes])
                return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
            })
        #expect(await count.total() == 1)
        #expect(render.basePrompt == instant && render.take.receipt.sent == 1)
        #expect(render.take.film?.beat == "对话反应")
        let direction = try #require(render.take.film)
        #expect(!direction.camera.isEmpty && render.prompt.contains(direction.camera))
        #expect(!direction.acting.isEmpty && render.prompt.contains("不摆拍"))
        let evidence = try #require(render.take.evidence)
        #expect(evidence.people == ["沈知微", "顾临"] && evidence.scope == .scene)
        #expect(evidence.excerpt(in: render.prompt) == direct.script.excerpt)
        #expect(evidence.excerpt(in: render.prompt.replacingOccurrences(of: "青衫", with: "白衣")) == nil)
        let stored = try JSONEncoder().encode(render.take)
        #expect(try JSONDecoder().decode(StoryCinemaTake.self, from: stored) == render.take)
        #expect(!String(decoding: stored, as: UTF8.self).contains(clothes))
        #expect(try await fixture.store.isCurrentIllustrationSource(origin, sessionID: session.id))
    }

    @Test func directScopeUsesVisiblePrefixAndTheRightDuplicateWithoutARecorder() throws {
        let id = UUID()
        let beat = "“快看那边！”"
        let tag = StoryInlineImageGuidance.directTag(for: beat)
        let prose = [
            "西厢里，林初铺开地图。", beat, tag, "次日，东门。", "一行不再展示的数据",
            "<private>幕后消息</private>", "<details>折叠机密</details>", "<!--评语-->",
            "山风吹乱顾临的衣襟。", beat, tag, "未来才出现的客人。"
        ].joined(separator: "\n")
        let row = StoryTurn(id: UUID(), sequence: 4, action: "私人玩家行动", narration: prose)
        let source = StoryIllustrationSource(turn: row)
        let session = StoryCinemaPage(sessionID: id, text: prose, turn: row)
        let pipeline = StoryRegexPipeline([try .init(.display, pattern: "一行不再展示的数据", replacement: "变量派生的秘密")])
        let display = StoryCinemaDisplay(sessionID: id, pipeline: pipeline, turns: [row])
        func resolve(_ scope: StoryCinemaScope, _ index: Int?, _ base: String) throws -> StoryDirectCinema? {
            let scene = StoryIllustrationScene(source: source, slot: "unmapped", originalPrompt: beat, imageIndex: index)
            return try StoryDirectCinema.resolve(page: session, display: display, scene: scene, base: base, scope: scope)
        }
        let first = try #require(try resolve(.scene, 0, beat))
        let fragment = try #require(try resolve(.fragment, 1, beat))
        let sameScene = try #require(try resolve(.scene, 1, beat))
        let until = try #require(try resolve(.throughMoment, 1, beat))
        #expect(first.script.excerpt.contains("西厢") && !first.script.excerpt.contains("东门"))
        #expect(!fragment.script.hasContext && !fragment.script.excerpt.contains("山风"))
        #expect(sameScene.script.excerpt.contains("东门") && sameScene.script.excerpt.contains("山风"))
        #expect(!sameScene.script.excerpt.contains("西厢") && sameScene.script.crossedScene)
        #expect(until.script.excerpt.contains("西厢") && until.script.excerpt.contains("东门"))
        #expect(until.script.cues == sameScene.script.cues && !until.script.cues.contains("林初"))
        for secret in ["未来", "私人", "幕后", "机密", "评语", "阅境直绘", "不再展示", "变量派生"] {
            #expect(!until.script.excerpt.contains(secret))
        }
        #expect(try resolve(.scene, nil, beat) == nil)
        #expect(try resolve(.scene, 1, "我手写的画面") == nil)
        // A script example, including an incomplete marker, cannot take
        // the first ordinal or move the second selection to the west wing.
        for sample in ["[img: 示例]", "[img: 未完", tag] {
            let panel = "<div><script>const hint='\(sample)'</script></div>"
            let text = [panel, "西厢。", beat, tag, "东门。", beat, tag, "次日。"].joined(separator: "\n")
            let page = StoryCinemaPage(sessionID: id, text: text, turn: nil)
            let projected = StoryCinemaDisplay(sessionID: id, pipeline: .init(), turns: [])
            for index in [0, 1] {
                let shot = StoryIllustrationScene(source: .init(opening: text), slot: "unmapped", originalPrompt: beat,
                                                 imageIndex: index, promptCount: 2)
                let choice = try #require(try StoryDirectCinema.moments(page: page, display: projected, scene: shot))
                #expect(choice.anchor == (index == 0 ? 1 : 3))
                #expect(choice.paragraphs == ["西厢。", beat, "东门。", beat, "次日。"])
            }
        }
        // The display regex hid the first of two identical tags. The remaining
        // ordinal 0 must not be rebound to the earlier scene at the west wing.
        let firstAtDoor = NSRegularExpression.escapedPattern(for: tag + "\n次日，东门。")
        let hidden = StoryRegexPipeline([try .init(.display, pattern: firstAtDoor, replacement: "次日，东门。")])
        let changed = StoryCinemaDisplay(sessionID: id, pipeline: hidden, turns: [row])
        let single = StoryIllustrationScene(source: source, slot: "unmapped", originalPrompt: beat, imageIndex: 0, promptCount: 1)
        #expect(throws: StoryCinemaIssue.stale) {
            try StoryDirectCinema.resolve(page: session, display: changed, scene: single, base: beat, scope: .scene)
        }
        #expect(throws: StoryCinemaIssue.stale) {
            try StoryDirectCinema.resolve(page: session, display: display, scene: single, base: beat, scope: .scene)
        }
        let authored = "作者不希望送出的前文。\n\(beat)\n" + StoryImageTagParser.tag(for: beat)
        let manual = StoryIllustrationScene(source: .init(opening: authored), slot: "manual", originalPrompt: beat, imageIndex: 0)
        #expect(try StoryDirectCinema.resolve(page: .init(sessionID: id, text: authored, turn: nil),
            display: display, scene: manual, base: beat, scope: .throughMoment) == nil)
    }

    @Test func directSourcesFollowForkAndRejectStaleSwipesAndRestrictedReplies() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "旅人", characterName: "舟子", isPureTavern: false)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                                                     profile: cast.applying(to: .init()), title: "暮渡")
        let id = session.id
        let moment = "舟子伸手。"
        let prose = "河上只有两人。\n" + moment + "\n" + StoryInlineImageGuidance.directTag(for: moment)
        let row = try await f.service.writeStoryMessage(prose, kind: .assistant, session: session, after: nil)
        let source = StoryIllustrationSource(turn: row)
        let scene = StoryIllustrationScene(source: source, slot: "first", originalPrompt: moment, imageIndex: 0)
        let parentDisplay = StoryCinemaDisplay(sessionID: id, pipeline: .init(), turns: [row])
        let parent = try #require(try await f.store.directCinemaPage(sessionID: id, source: source))
        let current = try #require(try StoryDirectCinema.resolve(page: parent, display: parentDisplay, scene: scene,
                                                                base: moment, scope: .scene))
        let child = try await f.service.forkStory(sessionID: id, after: 1, expectedCount: 1)
        let copied = try #require(try await f.store.directCinemaPage(sessionID: child.id, source: source))
        let turns = try await f.store.storyTurns(sessionID: child.id)
        let childDisplay = StoryCinemaDisplay(sessionID: child.id, pipeline: .init(), turns: turns)
        #expect(try StoryDirectCinema.resolve(page: copied, display: parentDisplay, scene: scene, base: moment, scope: .scene) == nil)
        #expect(try StoryDirectCinema.resolve(page: copied, display: childDisplay, scene: scene, base: moment, scope: .scene) == current)
        let sibling = StoryTurn(id: row.id, sequence: row.sequence, action: row.action, narration: prose,
                                envelope: .init(kind: .assistant, swipeIndex: 2))
        let otherSource = StoryIllustrationSource(turn: sibling)
        await #expect(throws: StoryCinemaIssue.stale) {
            try await f.store.directCinemaPage(sessionID: id, source: otherSource)
        }
        let other = try #require(turns.first)
        try await f.store.updateStoryTurnNarration(sessionID: child.id, turnID: other.id,
                                                  narration: prose.replacingOccurrences(of: "两人", with: "三人"))
        await #expect(throws: StoryCinemaIssue.stale) {
            try await f.store.directCinemaPage(sessionID: child.id, source: source)
        }
        #expect(try await f.store.directCinemaPage(sessionID: id, source: source)?.text == prose)
        let speaker = try #require(session.speakerID)
        var hearing = try await f.service.storyHearingPlan(for: session)
        let first = try #require(hearing.lines.first)
        hearing.setHearing(.absent, for: speaker, at: first)
        _ = try await f.service.saveStoryHearing(hearing)
        #expect(try await f.store.directCinemaPage(sessionID: id, source: source) == nil)
        let pure = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                                                  customOpening: prose, title: "纯酒馆")
        #expect(try await f.store.directCinemaPage(sessionID: pure.id, source: .init(opening: prose)) == nil)
    }

    @Test func directRetakeKeepsAliasesAmbiguityCurrentLookAndManualPermissionsSeparate() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set("directImage", forKey: StoryInlineImageGuidance.modeKey)
        defaults.set("sequential", forKey: StoryInlineImageGuidance.batchModeKey)
        defaults.set(true, forKey: StoryInlineImageGuidance.reuseSceneReferenceKey)
        let lines = ["昨日，顾南离开西厢。", "次日，东门。", "小禾的白发拂过青衫。", "阿宁蹙眉。", "“顾南没来吗？”"]
        let direct = try StoryDirectCinema.select(original: lines, visible: lines, scope: .throughMoment)
        let subject = StoryCharacterVisualSheet(name: "沈禾", aliases: ["小禾"], appearanceTokens: "杏眼，黑发", outfitTokens: "白袍")
        let old = StoryCharacterVisualSheet(name: "顾南", appearanceTokens: "红发")
        let both = StoryAppearance.directIdentities(in: "小禾的白发拂过顾南的肩头。", matching: [subject, old], viewpoint: nil)
        #expect(both.count == 2 && !both[0].contains("黑发") && both[0].contains("杏眼"))
        #expect(both.last?.contains("红发") == true)
        let first = StoryCharacterVisualSheet(name: "阿宁", appearanceTokens: "猫耳")
        let second = StoryCharacterVisualSheet(name: "阿宁", appearanceTokens: "角冠")
        var unknown = StoryCharacterVisualSheet(name: "东门", appearanceTokens: "龙角")
        unknown.dossier.isKnown = false
        let frame = StoryCinemaFrame(sheets: [subject, old, first, second, unknown],
            locations: [.init(name: "东门", features: "青砖"), .init(name: "西厢", features: "雕花窗")])
        let instant = try #require(lines.last)
        let retake = StoryCinemaRetake(action: .custom, detail: "镜头低一些")
        let shot = try StoryCinemaShot.plan(base: instant, retake: retake, style: .builtInPresets[0],
            genre: .general, frame: frame, cinema: .init(), size: "1024x1024", priorSetting: "/unused",
            direct: direct, defaults: defaults)
        #expect(shot.people == ["沈禾"] && shot.paths.isEmpty)
        let speech = ["小禾：顾南回来了吗？"]
        let dialogue = try StoryDirectCinema.select(original: speech, visible: speech, scope: .scene)
        let namedSpeaker = try StoryCinemaShot.plan(base: speech[0], retake: .init(), style: .builtInPresets[0],
            genre: .general, frame: frame, cinema: .init(), size: "1024x1024", direct: dialogue, defaults: defaults)
        #expect(namedSpeaker.people == ["沈禾"] && namedSpeaker.prompt.contains(speech[0]))
        #expect(!namedSpeaker.prompt.contains("红发"))
        #expect(shot.notes.contains { $0.contains("同名") })
        #expect(shot.prompt.contains("杏眼") && shot.prompt.contains("青砖") && shot.prompt.contains("白发"))
        for excluded in ["白袍", "黑发", "红发", "猫耳", "角冠", "龙角", "雕花窗"] {
            #expect(!shot.prompt.contains(excluded))
        }
        #expect(shot.prompt.contains(retake.detail) && !direct.script.excerpt.contains(retake.detail))
        StoryInlineImageGuidance.setSendReferenceImages(false, defaults: defaults)
        let override = StoryCinemaRetake(references: [.init(purpose: .identity, subject: "小禾", data: Data([1]))])
        #expect(throws: StoryCinemaIssue.disabledReferences) {
            try StoryCinemaShot.plan(base: instant, retake: override, style: .builtInPresets[0], genre: .general,
                                     frame: frame, cinema: .init(), size: "1024x1024", direct: direct, defaults: defaults)
        }
        let next = try StoryCinemaShot.plan(base: instant, retake: .init(), style: .builtInPresets[0], genre: .general,
            frame: frame, cinema: .init(), size: "1024x1024", direct: direct, defaults: defaults)
        #expect(next.paths.isEmpty && !next.prompt.contains(retake.detail))
    }

    @Test func directMomentWithoutJournalStopsAtTheNewBeatAndUsesOnlyTheHistoricalViewpoint() throws {
        let id = UUID()
        let first = "你身着青衫，腰间未佩腰牌。"
        let anchor = "“路上当心！”"
        let after = "石门关上。"
        let hidden = "很久以后才揭晓的事情。"
        let prose = [first, anchor, StoryInlineImageGuidance.directTag(for: anchor), after, hidden].joined(separator: "\n")
        let scene = StoryIllustrationScene(source: .init(opening: prose), slot: "0-text-1", originalPrompt: anchor, imageIndex: 0)
        let page = StoryCinemaPage(sessionID: id, text: prose, turn: nil, player: "青禾")
        let display = StoryCinemaDisplay(sessionID: id, pipeline: .init(), turns: [])
        let moments = try #require(try StoryDirectCinema.moments(page: page, display: display, scene: scene))
        #expect(moments.anchor == 1 && moments.paragraphs == [first, anchor, after, hidden])
        let early = try #require(try StoryDirectCinema.resolve(page: page, display: display, scene: scene, base: first,
                                                             scope: .throughMoment, offset: -1))
        let late = try #require(try StoryDirectCinema.resolve(page: page, display: display, scene: scene, base: after,
                                                            scope: .scene, offset: 1))
        #expect(early.script.excerpt.contains(first) && !early.script.excerpt.contains(anchor))
        #expect(late.script.excerpt.contains(after) && late.script.excerpt.contains(anchor))
        #expect(!late.script.excerpt.contains(hidden))
        #expect(try StoryDirectCinema.resolve(page: page, display: display, scene: scene, base: "手写想法",
                                               scope: .scene, offset: 1) == nil)
        let original = StoryCharacterVisualSheet(name: "青禾", isProtagonist: true, appearanceTokens: "杏眼")
        let another = StoryCharacterVisualSheet(name: "远舟", isProtagonist: true, appearanceTokens: "银瞳")
        let plan = try StoryCinemaShot.plan(base: first, retake: .init(action: .moment, offset: -1),
            style: .builtInPresets[0], genre: .general, frame: .init(sheets: [another, original]),
            cinema: .init(), size: "1024x1024", direct: early)
        #expect(plan.people == ["青禾"] && plan.prompt.contains("杏眼") && !plan.prompt.contains("远舟"))
        let quote = ["“你身着青衫，甚是合适。”"]
        let heard = try StoryDirectCinema.select(original: quote, visible: quote, scope: .scene, player: "青禾")
        #expect(heard.viewpoint == nil)
        let changed = StoryCinemaDisplay(sessionID: id, pipeline: .init([
            try .init(.display, pattern: after, replacement: "插件写入了另一段话")
        ]), turns: [])
        #expect(throws: StoryCinemaIssue.noMoment) {
            try StoryDirectCinema.moments(page: page, display: changed, scene: scene)
        }
        let ledger = try #require(try StoryIllustrationDirector.plan("只剩本段。\n【幕后】\n隐藏剧情！", limit: 1))
        #expect(ledger.paragraphs.map(\.text) == ["只剩本段。"])
        let privateParts = [
            first, "{{setvar::note}}", "这段不公开！", "{{/setvar}}",
            "{{setvar::key::{{getvar::nested}}", "这一句也不公开！", "}}",
            "{{//}}", "注释！", "{{///}}", after, "{{setvar::unfinished::", "仍在变量内！"
        ].joined(separator: "\n")
        let safe = try #require(try StoryIllustrationDirector.plan(privateParts, limit: 2))
        #expect(safe.paragraphs.map(\.text) == [first, after])
        let annotated = try safe.directImage(pace: .sequence)
        #expect(annotated.prompts == [first, after])
        #expect(StoryInlineImageGuidance.historyText(annotated.text) == privateParts)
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
        #expect(inline.contains("[img: 中文画面描述]") && inline.contains("1 到 1"))
        #expect(inline.contains("灯火倒映水面") && !inline.contains("码头俯瞰街巷"))
        #expect(professional.contains("码头俯瞰街巷") && professional.contains("JSON array"))
        StoryInlineImageGuidance.setPromptLanguage(.english, defaults: defaults)
        #expect(StoryInlineImageGuidance.formatGuidance(defaults: defaults).contains("[img: 英文画面描述]"))
        StoryInlineImageGuidance.setPromptLanguage(.chinese, defaults: defaults)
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
        let expectedEditsURL = try #require(URL(string: "https://fixture.invalid/v1/images/edits"))
        let expectedBytes = try #require(Data(base64Encoded: Self.tiny))
        let rendered = try await StoryCinemaShot.submit(chosen, base: base, retake: retake,
            configuration: .init(endpoint: endpoint, model: "test"), automatic: false, sessionID: UUID(), turn: 7,
            preflight: {}, fetch: { request in
                await count.increment()
                #expect(request.url == expectedEditsURL)
                let parsed = try StoryMultipartRequestParser.parse(request)
                let prompt = try #require(parsed.fields["prompt"])
                #expect(prompt.contains("白发") && !prompt.contains("黑发"))
                #expect(prompt.contains("女性") && prompt.contains("渡口") && !prompt.contains("林衣"))
                #expect(prompt.contains("Identity only") && prompt.contains("Pull back"))
                #expect(parsed.fields["size"] == "1536x1024")
                #expect(parsed.images == [expectedBytes])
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
        let expectedEditsURL = try #require(URL(string: "https://fixture.invalid/v1/images/edits"))
        let send: StoryImageGenerator.Fetch = { request in
            await count.increment()
            #expect(request.url == expectedEditsURL)
            let parsed = try StoryMultipartRequestParser.parse(request)
            #expect(parsed.images == [pixels])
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
        let oldTake = StoryCinemaTake(action: .moment, offset: -1, labels: ["构图"], receipt: receipt, size: "1536x1024")
        let oldBytes = try JSONEncoder().encode(oldTake)
        #expect(try JSONDecoder().decode(StoryCinemaTake.self, from: oldBytes).evidence == nil)
        let evidence = try #require(StoryCinemaEvidence(scope: .scene, people: ["旅人"], excerpt: "新", submitted: "新"))
        let take = StoryCinemaTake(action: .moment, offset: -1, labels: ["构图"], receipt: receipt,
                                   size: "1536x1024", evidence: evidence)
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
        #expect(copy.take?.evidence?.excerpt(in: copy.prompt) == "新")
        _ = try Archive.chooseStyleReference(nil, sessionID: child, root: root)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: child, root: root) == nil)
        #expect(try Archive.styleReferencePath(for: scene, sessionID: source, root: root) != nil)
        #expect(try Data(contentsOf: Archive.imageURL(for: copy, root: root)) == Data([2]))
        _ = try Archive.select(copy.id, sessionID: child, root: root)
        #expect(try Archive.records(sessionID: source, root: root).first(where: \.isSelected)?.id == previous.id)
    }

    @Test func openingDirectorAdviceExplainsTheMissingStepWithoutChoosingAnotherRoute() throws {
        typealias Route = StoryDirectorRouting
        let url = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let text = "旧渡口，灯船靠岸。"
        let model = StoryModelConfiguration(endpoint: url, model: "scene")
        var read = [Route.Role]()
        let selected = try Route.choose(dedicated: false, followChat: true) { role -> String? in
            read.append(role)
            return role == .chat ? "chat" : nil
        }
        #expect(selected.role == .chat && read == [.summary, .chat])
        read.removeAll()
        do {
            _ = try Route.choose(dedicated: true, followChat: true) { role -> String? in
                read.append(role)
                return nil
            }
            Issue.record("A deleted profile must remain visible as a problem")
        } catch let issue as Route.Issue {
            #expect(issue == .unavailable(.director) && issue.destination == .director)
        }
        #expect(read == [.director])
        read.removeAll()
        do {
            _ = try Route.choose(dedicated: false, followChat: true) { role -> String? in
                read.append(role)
                throw StoryCinemaIssue.unavailable
            }
            Issue.record("An unreadable summary profile must not fall back to chat")
        } catch let issue as Route.Issue {
            #expect(issue == .unavailable(.summary) && issue.destination == .summary)
        }
        #expect(read == [.summary])

        var textReads = 0, imageReads = 0
        func check(_ mode: StoryInlineImageGuidance.Mode, prose: String? = nil, automatic: Bool = true,
                   select: Bool = true, draw: Bool = true, image: Bool = true,
                   problem: Route.Issue? = nil) -> StoryOpeningIllustration {
            StoryOpeningIllustration.decide(prose ?? text, mode: mode, automatic: automatic,
                selectAutomatically: select, drawAutomatically: draw, resolve: {
                    textReads += 1
                    if let problem { throw problem }
                    return (.summary, model)
                }, hasImage: {
                    imageReads += 1
                    return image
                })
        }
        #expect(check(.off) == .skip)
        #expect(check(.inline) == .skip)
        #expect(check(.directorAPI, select: false) == .skip)
        #expect(check(.directorAPI, draw: false) == .skip)
        #expect(check(.directorAPI, prose: text + "\n[img: boats at dusk]") == .skip)
        #expect(check(.directorAPI, prose: "<summary>待续</summary>") == .skip)
        #expect(textReads == 0 && imageReads == 0)
        #expect(check(.directImage) == .ready)
        #expect(check(.directImage, image: false) == .attention(.missingImage))
        #expect(textReads == 0 && imageReads == 2)
        #expect(check(.directorAPI, problem: .missingDirector) == .attention(.missingDirector))
        #expect(check(.directorAPI, problem: .unavailable(.director)) == .attention(.unavailable(.director)))
        #expect(imageReads == 2)
        #expect(check(.directorAPI, image: false) == .attention(.missingImage))
        #expect(check(.directorAPI) == .attention(.needsConsent(.summary)))
        #expect(check(.directorAPI, automatic: false) == .ready)
        #expect(Route.Issue.missingDirector.destination == .summary && Route.Issue.missingImage.destination == .image)
        #expect(Route.Issue.unavailable(.chat).destination == .chat)
    }

    @Test func openingIllustrationsPreserveGreetingMacrosAndCannotRaceAnEditOrFirstTurn() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "闻溪", characterName: "沈禾", isPureTavern: false)
        let template = "{{user}}抬眼望去。\n{{char}}在桥边举起一盏灯。"
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "闻溪", premise: "",
            profile: cast.applying(to: .init()), customOpening: template, title: "桥畔")
        let opening = try #require(session.displayOpening)
        let plan = try #require(try StoryIllustrationDirector.plan(opening, limit: 2))
        let local = try plan.directImage(pace: .sequence)
        let annotated = try await f.store.attachOpeningIllustrations(local, expected: session)
        let stored = try #require(annotated.customOpening)
        let shown = try #require(annotated.displayOpening)
        var raw = stored
        for prompt in local.prompts {
            raw = raw.replacingOccurrences(of: "\n" + StoryInlineImageGuidance.directTag(for: prompt) + "\n", with: "")
        }
        #expect(raw == template)
        #expect(StoryInlineImageGuidance.historyText(shown) == opening)
        #expect(stored.contains("{{char}}") && stored.contains("{{user}}"))
        #expect(!StoryIllustrationDirector.canIllustrateProse(shown))
        do {
            _ = try await f.store.attachOpeningIllustrations(local, expected: session)
            Issue.record("The unannotated opening is stale even before a turn is added")
        } catch StoryTurnError.staleCount {}
        let restored = try await f.store.updateStoryProfileAndOpening(sessionID: session.id, profile: nil, customOpening: template)
        let professional = try plan.applying(#"[{"paragraph":2,"prompt":"River light"}]"#)
        #expect(try professional.annotatedGreeting(for: restored).contains("{{char}}"))
        let row = try await f.service.writeStoryMessage("第一幕已开始。", kind: .assistant, session: restored, after: nil)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let display = StoryCinemaDisplay(sessionID: session.id, pipeline: .init(), turns: [row], defaults: defaults)
        let previous = await display.previous(before: .init(turn: row), store: f.store)
        #expect(previous?.source.sequence == 0 && previous?.source.contentDigest == StoryIllustrationSource.digest(opening))
        defaults.set(StoryCinemaScope.fragment.rawValue, forKey: StoryCinemaScope.key)
        let fragment = StoryCinemaDisplay(sessionID: session.id, pipeline: .init(), turns: [row], defaults: defaults)
        #expect(await fragment.previous(before: .init(turn: row), store: f.store) == nil)
        do {
            _ = try await f.store.attachOpeningIllustrations(professional, expected: restored)
            Issue.record("A late director must not revise the prologue under an active turn")
        } catch StoryTurnError.staleCount {}
        let rows = try await f.store.storyTurns(sessionID: session.id)
        #expect(rows.count == 1 && rows.first?.narration == "第一幕已开始。")
    }

    @Test func modelContextIsOptInAndBoundToThisBranchCandidateAndText() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let base = "Lamp reflected in the stream"
        let text = "入夜，溪水微涨。\n沈禾蹲下看着灯影。\n[img: \(base)]\n随后水面冻结。"
        let row = StoryTurn(id: UUID(), sequence: 1, action: "靠近", narration: text)
        let source = StoryIllustrationSource(turn: row)
        let scene = StoryIllustrationScene(source: source, slot: "tag", originalPrompt: base, imageIndex: 0)
        let page = StoryCinemaPage(sessionID: id, text: text, turn: row)
        func resolve(_ origin: StoryFilmOrigin?) throws -> StoryDirectCinema? {
            let display = StoryCinemaDisplay(sessionID: id, pipeline: .init(), turns: [row], defaults: defaults)
            return try StoryDirectCinema.resolve(page: page, display: display, scene: scene, base: base, scope: .scene,
                                                 origin: origin)
        }
        for kind in [StoryFilmOrigin.Kind.inline, .directorAPI] {
            let origin = StoryFilmOrigin(kind: kind, sessionID: id, source: source)
            defaults.set(kind.rawValue, forKey: StoryInlineImageGuidance.modeKey)
            defaults.removeObject(forKey: StoryCinemaScope.modelContextKey)
            #expect(try resolve(origin) == nil)
            defaults.set(true, forKey: StoryCinemaScope.modelContextKey)
            #expect(try resolve(nil) == nil)
            let wrong = StoryFilmOrigin(kind: kind, sessionID: UUID(), source: source)
            #expect(try resolve(wrong) == nil)
            let other = StoryTurn(id: row.id, sequence: 1, action: row.action, narration: text,
                                  envelope: .init(kind: .assistant, swipeIndex: 1))
            #expect(!origin.matches(sessionID: id, source: .init(turn: other)))
            let changed = StoryTurn(id: row.id, sequence: 1, action: row.action, narration: text + "晚回")
            #expect(!origin.matches(sessionID: id, source: .init(turn: changed)))
            let verified = try #require(try resolve(origin))
            let request = try StoryCinemaShot.plan(base: base, retake: .init(), style: .builtInPresets[0],
                genre: .general, frame: .init(), cinema: .init(), size: "1024x1024", direct: verified, defaults: defaults)
            #expect(request.film?.origin == origin && request.film?.camera == "")
            #expect(request.prompt.contains("溪水微涨") && request.prompt.contains("沈禾蹲下"))
            #expect(request.prompt.components(separatedBy: base).count == 2 && !request.prompt.contains("水面冻结"))
            defaults.set("off", forKey: StoryInlineImageGuidance.modeKey)
            #expect(!origin.permits(.off, defaults: defaults))
            #expect(try resolve(origin) == nil)
        }
    }

    @Test func directionUsesOnlyVisibleGesturesAndTheCurrentBodyPlaceAndBeat() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("directImage", forKey: StoryInlineImageGuidance.modeKey)
        var actor = StoryCharacterVisualSheet(name: "沈禾", aliases: ["阿禾"], appearanceTokens: "杏眼")
        let other = StoryCharacterVisualSheet(name: "顾临", appearanceTokens: "长眉")
        actor.dossier[.personality] = "沉静"
        actor.dossier[.habits] = "紧张时摩挲玉戒"
        actor.dossier[.past] = "曾遭到背叛，另有未说出的过往"
        actor.dossier[.innerSelf] = "想逃回暗巷"
        actor.dossier.privateNotes = "绝密信物"
        actor.dossier.mood = "紧张"
        var bond = StoryPersonBond()
        bond.assign("高", axis: .vigilance, origin: .story, turn: 1)
        bond.assign("深", axis: .trust, origin: .story, turn: 2)
        actor.dossier.relations[other.id] = bond
        let place = StoryCinemaLocation(name: "松亭", features: "石桌")
        let remote = StoryCinemaLocation(name: "江楼", features: "飞檐")
        let sites = [place, remote]
        let earlier = "松亭的石桌上放着折扇。阿禾站在左侧，右手拿着纸伞，衣袖湿透，肩头受伤，望向顾临。"
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "等候", narration: earlier)
        let prior = StoryFilmCarry(source: .init(turn: turn), cues: earlier, people: [actor, other], locations: sites)
        let now = "松亭中，沈禾对顾临点头。"
        var cinema = StoryCinemaSettings()
        func prepare(_ text: String, scope: StoryCinemaScope = .scene, index: Int = 2,
                     action: StoryCinemaAction = .redraw) throws -> StoryCinemaShot.Plan {
            let direct = try StoryDirectCinema.select(original: [text], visible: [text], scope: scope)
            return try StoryCinemaShot.plan(base: text, retake: .init(action: action), style: .builtInPresets[0],
                genre: .general, frame: .init(sheets: [actor, other], locations: sites), cinema: cinema,
                size: "1024x1024", direct: direct, prior: prior, turn: index, defaults: defaults)
        }
        let shot = try prepare(now)
        let film = try #require(shot.film)
        #expect(film.previousTurn == 1 && film.people == ["沈禾", "顾临"])
        for visible in ["石桌上放着折扇", "站在左侧", "拿着纸伞", "衣袖湿透", "肩头受伤", "望向顾临", "先观察", "戒面", "保留距离"] {
            #expect(shot.prompt.contains(visible))
        }
        for hidden in ["摩挲玉戒", "背叛", "未说出的过往", "暗巷", "绝密信物", "关切中仍留", "飞檐"] {
            #expect(!shot.prompt.contains(hidden))
        }
        let intended = try prepare("松亭中，沈禾皱眉，打算把伞交给顾临。")
        #expect(intended.film?.beat == "神态" && intended.prompt.contains("拿着纸伞"))
        let denied = try prepare("松亭中，沈禾并没有把伞交给顾临。")
        #expect(denied.film?.beat != "人物互动" && denied.prompt.contains("拿着纸伞"))
        let changed = try prepare("松亭的石桌上空无一物。沈禾把伞交给顾临。沈禾移到右边，伤口已愈合，衣袖干透，闭眼，松了口气。")
        #expect(changed.film?.continuity.isEmpty == true)
        #expect(!changed.prompt.contains("戒面") && changed.prompt.contains("肩颈稍松"))
        let table = try prepare("松亭中，沈禾走到桌边。沈禾看向桌上的东西。")
        #expect(table.film?.continuity.contains(where: { $0.contains("折扇") }) == true)
        let empty = try prepare("松亭中，沈禾走到桌边。石桌已经成了空桌。")
        #expect(empty.film?.continuity.contains(where: { $0.contains("折扇") }) == false)
        let taken = try prepare("松亭中，沈禾走到桌边。沈禾取走了桌上的折扇。")
        #expect(taken.film?.continuity.contains(where: { $0.contains("折扇") }) == false)
        let away = try prepare("沈禾独自坐下。")
        #expect(!away.prompt.contains("顾临") && !away.prompt.contains("折扇"))
        #expect(try prepare("江楼里，沈禾沉默。").film?.previousTurn == nil)
        #expect(try prepare("翌日，沈禾守在松亭。").film?.previousTurn == nil)
        #expect(try prepare(now, scope: .fragment).film?.previousTurn == nil)
        #expect(try prepare(now, index: 3).film?.previousTurn == nil)
        var player = actor
        player.isProtagonist = true
        let seen = StoryFilmCarry(source: .init(turn: turn), cues: "你站在门边，右手提灯。", people: [player],
                                  viewpoint: player.name)
        #expect(seen.observations[player.id]?.contains(where: { $0.text == "右手提灯" }) == true)
        let unknown = StoryFilmCarry(source: .init(turn: turn), cues: "你站在门边，右手提灯。", people: [player])
        #expect(unknown.observations.isEmpty)
        actor.bodyIdentity = UUID()
        #expect(try !prepare("沈禾抬起头。").prompt.contains("纸伞"))
        cinema[.performance].enabled = false
        cinema[.continuity].enabled = false
        let closer = try prepare(now, action: .closer)
        #expect(closer.film?.camera == "" && closer.film?.acting.isEmpty == true)
        #expect(closer.film?.previousTurn == nil && closer.prompt.contains("Move closer"))
        cinema[.identity].enabled = false
        #expect(try prepare(now).people.isEmpty)
    }

    @Test func cinematicArtAndApprovedPreferencesStayIndependentOfStoryAndPresetTransfers() throws {
        let key = UUID().uuidString, destination = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        let imported = try #require(UserDefaults(suiteName: destination))
        defer {
            defaults.removePersistentDomain(forName: key)
            imported.removePersistentDomain(forName: destination)
        }
        var cinema = StoryCinemaSettings()
        cinema.design[.architecture] = "保留木构榫卯"
        cinema.design[.palette] = "青灰色调"
        cinema.design[.effects] = "微光映在周围"
        cinema.design[.character] = "保留个体差异"
        cinema.design[.wardrobe] = "布料有重量"
        cinema.design.motifs = [.init(name: "青云宗", design: "云纹压边")]
        try cinema.save(defaults: defaults)
        #expect(StoryCinemaSettings.load(defaults: defaults) == cinema)
        var actor = StoryCharacterVisualSheet(name: "阿禾", appearanceTokens: "杏眼")
        actor.dossier.faction = "青云宗"
        let note = StoryCinemaTaste(module: .camera, text: "喜欢窗棂框景")
        #expect(StoryCinemaTaste.load(defaults: defaults).isEmpty)
        try StoryCinemaTaste.save([note], defaults: defaults)
        func plan(_ text: String, action: StoryCinemaAction = .redraw) throws -> StoryCinemaShot.Plan {
            try StoryCinemaShot.plan(base: text, retake: .init(action: action), style: .builtInPresets[0],
                genre: .general, frame: .init(sheets: [actor]), cinema: cinema, size: "1024x1024", defaults: defaults)
        }
        let individual = try plan("阿禾走过街角。")
        #expect(individual.prompt.contains("仅用于阿禾的服饰细节 · 云纹压边"))
        #expect(individual.prompt.contains("喜欢窗棂框景") && individual.film?.art.count == 6)
        let original = try StoryCinemaShot.plan(base: "阿禾走过街角。", retake: .init(), style: .builtInPresets[0],
            genre: .general, frame: .init(sheets: [actor]), cinema: cinema, size: "1024x1024", filmEnabled: false, defaults: defaults)
        #expect(original.film == nil && !original.prompt.contains("喜欢窗棂框景") && !original.prompt.contains("云纹压边"))
        var future = StoryCharacterVisualSheet(name: "访客")
        future.dossier.assign("青云宗", key: StoryPersonField.faction.rawValue, origin: .story, turn: 8)
        let atSeven = cinema.design.directions(cinema, cues: "访客沏茶。", people: [future], turn: 7)
        #expect(!atSeven.joined().contains("云纹压边"))
        #expect(try !plan("灯光落在街角。").prompt.contains("云纹压边"))
        #expect(try plan("青云宗的山门。").prompt.contains("青云宗 · 云纹压边"))
        #expect(try !plan("阿禾走过街角。", action: .wider).prompt.contains("喜欢窗棂框景"))
        let package = try StoryCinemaPreset.export([.art], defaults: defaults)
        let json = String(decoding: package, as: UTF8.self)
        #expect(!json.contains("喜欢窗棂框景") && json.contains("云纹压边"))
        try StoryCinemaPreset.apply(package, defaults: imported)
        #expect(StoryCinemaSettings.load(defaults: imported).design == cinema.design)
        #expect(StoryCinemaTaste.load(defaults: imported).isEmpty)
        let onlyLight = try StoryCinemaPreset.export([.lighting], defaults: defaults)
        #expect(!String(decoding: onlyLight, as: UTF8.self).contains("云纹压边"))
        var update = note
        update.text = "多用留白"
        update.enabled = false
        try StoryCinemaTaste.save([update], defaults: defaults)
        #expect(StoryCinemaTaste.load(defaults: defaults) == [update])
        #expect(try plan("阿禾回头。").film?.preferences.isEmpty == true)
        update.enabled = true
        try StoryCinemaTaste.save([update], defaults: defaults)
        #expect(try plan("阿禾回头。").prompt.contains("多用留白"))
        cinema[.art].enabled = false
        cinema[.camera].enabled = false
        let disabled = try plan("阿禾回头。")
        #expect(disabled.film?.art.isEmpty == true && disabled.film?.preferences.isEmpty == true)
        try StoryCinemaTaste.save([], defaults: defaults)
        #expect(StoryCinemaTaste.load(defaults: defaults).isEmpty)
        #expect(actor.dossier.faction == "青云宗")
    }

    // A display-only preset must not send hidden text or computed replacements
    // to a second model. Editing its numbered answer must still use raw offsets.
    @Test func directorUsesOnlyUnchangedTheaterLinesForOpeningCurrentAndPriorTurns() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "摆渡人", premise: "",
            profile: StoryCast(playerName: "摆渡人", characterName: "船客", isPureTavern: false).applying(to: .init()),
            title: "灯火")
        let rules = StoryRegexPipeline([
            try .init(.display, pattern: "灰页[^\\r\\n]*", replacement: ""),
            try .init(.display, pattern: "墨页[^\\r\\n]*", replacement: "仅供屏幕显示的变量")
        ])
        let old = try await f.service.writeStoryMessage("旧桥亮起一盏灯。\n灰页前一幕的结局", kind: .assistant, session: session, after: nil)
        let prior = try await f.service.writeStoryMessage("船靠岸了。\n墨页上幕的幕后指令", kind: .assistant, session: session, after: old)
        let raw = "灰页未揭晓的身份\n岸上有一只🐈。\n墨页未显示的人名\n她放下船桨。"
        let row = try await f.service.writeStoryMessage(raw, kind: .assistant, session: session, after: prior)
        let history = try await f.store.storyIllustrationContext(session: session, before: row.sequence, includeFacts: true)
        let display = StoryCinemaDisplay(sessionID: session.id, pipeline: rules, turns: [old, prior, row])
        let page = StoryCinemaPage(sessionID: session.id, text: row.narration, turn: row)
        let plan = try #require(try StoryIllustrationDirector.plan(page: page, display: display, limit: 2))
        #expect(plan.paragraphs.map(\.text) == ["岸上有一只🐈。", "她放下船桨。"])
        let isolated = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: isolated))
        defer { defaults.removePersistentDomain(forName: isolated) }
        var cinema = StoryCinemaSettings()
        cinema[.continuity].enabled = true
        func script() throws -> [String: Any] {
            let data = try StoryIllustrationDirector.requestBody(model: "synthetic", plan: plan, session: session,
                turn: row.sequence, priorTurns: history.history, display: display, sheets: [], cinema: cinema, defaults: defaults)
            let wire = String(decoding: data, as: UTF8.self)
            for secret in ["灰页", "墨页", "仅供屏幕", "结局", "幕后指令", "未揭晓", "未显示"] {
                #expect(!wire.contains(secret))
            }
            let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let messages = try #require(body["messages"] as? [[String: String]])
            let json = try #require(messages.last?["content"])
            return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }
        let payload = try script()
        #expect((payload["recentFacts"] as? [String]) == ["旧桥亮起一盏灯。", "船靠岸了。"])
        let passages = try #require(payload["paragraphs"] as? [[String: Any]])
        #expect(passages.compactMap { $0["paragraph"] as? Int } == [1, 2])
        StoryInlineImageGuidance.setIncludeSceneFacts(false, defaults: defaults)
        let withoutHistory = try script()
        #expect((withoutHistory["recentFacts"] as? [String]) == [])
        let result = try plan.applying(#"[{"paragraph":1,"prompt":"a cat"}]"#)
        #expect(result.text == raw.replacingOccurrences(of: "🐈。", with: "🐈。\n" + StoryImageTagParser.tag(for: "a cat") + "\n"))
        let saved = try await f.store.attachStoryIllustration(result, sessionID: session.id, expected: row)
        #expect(saved.narration.utf8.elementsEqual(result.text.utf8))
        let opening = StoryCinemaPage(sessionID: session.id, text: "灰页序幕\n渔火渐近。", turn: nil)
        let start = try #require(try StoryIllustrationDirector.plan(page: opening, display: display, limit: 1))
        #expect(try start.directImage(pace: .sequence).prompts == ["渔火渐近。"])
        let hidden = StoryCinemaPage(sessionID: session.id, text: "灰页只有隐藏内容", turn: nil)
        #expect(try StoryIllustrationDirector.plan(page: hidden, display: display, limit: 1) == nil)
        let stale = StoryCinemaDisplay(sessionID: session.id, pipeline: rules, turns: [old, prior])
        #expect(throws: StoryIllustrationDirector.Failure.displayChanged) {
            try StoryIllustrationDirector.plan(page: page, display: stale, limit: 1)
        }
    }

    @Test func oneDirectorScriptPlansSeveralFramesAndNeverExposesPrivateBackstory() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "旅人", characterName: "沈禾", isPureTavern: false)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                                                     profile: cast.applying(to: .init()), title: "暮渡")
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let script = "<thinking>隐藏理由</thinking>沈禾在河边停住。\n沈禾皱眉：“要是阿舟也在就好。”\n水面只剩涟漪。"
        let plan = try #require(try StoryIllustrationDirector.plan(script, limit: 3))
        var actor = StoryCharacterVisualSheet(name: "沈禾", appearanceTokens: "杏眼")
        actor.dossier[.past] = "曾遭到背叛，认得失踪的船夫"
        actor.dossier.privateNotes = "深藏的秘密"
        let absent = StoryCharacterVisualSheet(name: "阿舟", appearanceTokens: "绿眸")
        let cinema = StoryCinemaSettings()
        let bytes = try StoryIllustrationDirector.requestBody(model: "test-director", plan: plan, session: session,
            turn: 1, priorTurns: [], display: .init(sessionID: session.id, pipeline: .init(), turns: []),
            sheets: [actor, absent], cinema: cinema, defaults: defaults)
        let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect((json["model"] as? String) == "test-director" && messages.count == 2)
        let system = try #require(messages.first?["content"])
        #expect(system.contains("1 到 3") && system.contains("JSON array") && !system.contains("[img:"))
        let user = try #require(messages.last?["content"])
        for hidden in ["隐藏理由", "背叛", "失踪的船夫", "深藏的秘密", "绿眸"] { #expect(!user.contains(hidden)) }
        #expect(user.contains("杏眼") && user.contains("先观察"))
        let scriptJSON = try #require(try JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
        let paragraphs = try #require(scriptJSON["paragraphs"] as? [[String: Any]])
        #expect(paragraphs.count == 3)
        let answer = #"[{"paragraph":1,"prompt":"At the river"},{"paragraph":2,"prompt":"A frown"},{"paragraph":3,"prompt":"Ripples"}]"#
        let annotated = try plan.applying(answer)
        #expect(annotated.prompts == ["At the river", "A frown", "Ripples"])
        #expect(annotated.belongs(to: script) && !annotated.belongs(to: annotated.text))
        let next = StoryInlineImageGuidance.formatGuidance(defaults: defaults)
        #expect(!next.contains("先观察") && !next.contains("失踪的船夫"))
    }

    @Test func chineseDirectorSupportsSceneryShotsExplicitCharactersPinyinMatchingAndReferenceLabels() throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }

        #expect(StoryInlineImageGuidance.promptLanguage(defaults: defaults) == .chinese)
        #expect(StoryInlineImageGuidance.shotMix(defaults: defaults) == .balanced)

        let script = "你与沈盈并肩站在石阶前。\n远处夕阳沉入海面，空无一人的孤亭立在崖边。"
        let plan = try #require(try StoryIllustrationDirector.plan(script, limit: 2))
        let reply = #"""
        [
          {"paragraph":1,"shotType":"character","characters":["月","沈盈"],"prompt":"左侧少年转身微笑，右侧少女收起长剑。"},
          {"paragraph":2,"shotType":"scenery","characters":[],"prompt":"落日沉入海面，空无一人的孤亭矗立在晚风崖边。"}
        ]
        """#
        let applied = try plan.applying(reply)
        #expect(applied.prompts.count == 2)
        #expect(applied.prompts[0].contains("月") && applied.prompts[0].contains("沈盈"))
        #expect(!applied.prompts[1].contains("画面人物"))

        // Pinyin fallback matches Chinese-named characters even in English prompts.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let portraitURL = tempDir.appendingPathComponent("shenying.png")
        let pngBytes = try #require(Data(base64Encoded: Self.tiny))
        try pngBytes.write(to: portraitURL)
        let fang = StoryCharacterVisualSheet(name: "沈盈", appearanceTokens: "古铜肤色，高马尾",
                                             outfitTokens: "旧青色宗门长袍", weaponAndPropsTokens: "玄铁长枪",
                                             referenceImagePath: portraitURL.path)
        let matchedEN = StoryCharacterVisualStore.matchedSheets(for: "Shen Ying smiles beneath the sunset", in: [fang])
        #expect(matchedEN.map(\.name) == ["沈盈"])

        defaults.set(StoryInlineImageGuidance.Mode.directorAPI.rawValue, forKey: StoryInlineImageGuidance.modeKey)
        let frame = StoryCinemaFrame(sheets: [fang])
        let shot = try StoryCinemaShot.plan(
            base: "沈盈披着素白披风立于石阶旁回首微笑。",
            retake: .init(),
            style: try #require(StoryImageStylePreset.builtInPresets.first { $0.id == "guofeng-cinema" }),
            genre: .xianxia,
            frame: frame,
            cinema: .init(),
            size: "1024x1024",
            defaults: defaults
        )
        #expect(shot.paths == [portraitURL.path])
        #expect(shot.prompt.contains("【参考图人物绑定】") && shot.prompt.contains("沈盈"))
        #expect(shot.prompt.contains("东方武侠仙侠电影实景剧照"))
        // Director mode trusts the director's exact staging without forcing stale outfit/weapon boilerplate.
        #expect(!shot.prompt.contains("旧青色宗门长袍") && !shot.prompt.contains("玄铁长枪"))
        #expect(shot.film?.acting.isEmpty == true)
    }

    @Test func referenceImageUsesStandardMultipartEditsAndFallsBackToJSONOn404() async throws {
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let bytes = try #require(Data(base64Encoded: Self.tiny))
        let retake = StoryCinemaRetake(references: [.init(purpose: .identity, subject: "沈盈", data: bytes)])
        let plan = try StoryCinemaShot.plan(base: "沈盈立于檐下。", retake: retake, style: .builtInPresets[0],
                                             genre: .general, frame: .init(), cinema: .init(),
                                             size: "1024x1024", defaults: defaults)
        let generationsURL = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let editsURL = try #require(URL(string: "https://fixture.invalid/v1/images/edits"))
        let config = StoryImageModelConfiguration(endpoint: generationsURL, model: "gpt-image-test",
                                                  size: "1024x1024", quality: "high", style: "vivid")
        actor Recorder {
            var urls: [URL] = []
            func record(_ url: URL) { urls.append(url) }
        }
        let recorder = Recorder()
        let rendered = try await StoryCinemaShot.submit(
            plan, base: "沈盈立于檐下。", retake: retake, configuration: config,
            automatic: false, sessionID: UUID(), turn: 1, preflight: {},
            fetch: { request in
                let url = try #require(request.url)
                await recorder.record(url)
                if url == editsURL {
                    let parsed = try StoryMultipartRequestParser.parse(request)
                    #expect(parsed.fields["model"] == "gpt-image-test")
                    #expect(parsed.fields["size"] == "1024x1024")
                    #expect(parsed.fields["quality"] == "high")
                    #expect(parsed.fields["style"] == nil) // /v1/images/edits omits style
                    #expect(parsed.images == [bytes])
                    throw StoryModelTransportError.http(404)
                }
                #expect(url == generationsURL)
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                let body = try #require(request.httpBody)
                let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let refs = try #require(json["reference_images"] as? [String])
                #expect(refs == ["data:image/png;base64," + bytes.base64EncodedString()])
                return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
            }
        )
        #expect(await recorder.urls == [editsURL, generationsURL])
        #expect(rendered.take.receipt.sent == 1 && rendered.take.receipt.accepted)
        #expect(rendered.imageData == Data([0, 255, 1]))
    }

    @Test func fallbackRoutingSwitchesAcrossTextAndImageBackupsAndAppliesZeroOOCArtistic400Retry() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1. Ordered storage, deduplication, and deletion cleanup.
        let id1 = UUID(), id2 = UUID()
        StoryModelFallbackRouting.setProfileIDs([id1, id2, id1], for: .summary, defaults: defaults)
        #expect(StoryModelFallbackRouting.profileIDs(for: .summary, defaults: defaults) == [id1, id2])
        StoryModelFallbackRouting.removeProfileID(id1, defaults: defaults)
        #expect(StoryModelFallbackRouting.profileIDs(for: .summary, defaults: defaults) == [id2])

        // 2. Text multi-level fallback: primary 503 -> backup1 429 -> backup2 200 (with model rewrite),
        //    plus verifying mid-stream partial output prevents fallback.
        let epPrimary = try #require(URL(string: "https://primary.invalid/v1/chat/completions"))
        let epB1 = try #require(URL(string: "https://backup1.invalid/v1/chat/completions"))
        let epB2 = try #require(URL(string: "https://backup2.invalid/v1/chat/completions"))
        let primaryText = StoryModelConfiguration(endpoint: epPrimary, model: "model-4h")
        let b1Text = StoryModelVault.FallbackTextRoute(id: UUID(), name: "备用1", configuration: .init(endpoint: epB1, model: "model-3.8f"))
        let b2Text = StoryModelVault.FallbackTextRoute(id: UUID(), name: "备用2", configuration: .init(endpoint: epB2, model: "model-flash"))
        let textBody = try JSONSerialization.data(withJSONObject: ["model": "model-4h", "messages": [["role": "user", "content": "hi"]]])
        actor TextTrace {
            var models: [String] = []
            func record(_ model: String) { models.append(model) }
        }
        let textTrace = TextTrace()
        let textResult = try await StoryModelTransport.runWithFallbacks(
            primary: primaryText, role: .summary, fallbacks: [b1Text, b2Text], body: textBody, onPartial: { _ in }
        ) { cfg, body, _ in
            let parsed = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let bodyModel = try #require(parsed["model"] as? String)
            #expect(bodyModel == cfg.model)
            await textTrace.record(cfg.model)
            if cfg.model == "model-4h" { throw StoryModelTransportError.http(503) }
            if cfg.model == "model-3.8f" { throw StoryModelTransportError.http(429) }
            return "backup2-ok"
        }
        #expect(textResult == "backup2-ok")
        #expect(await textTrace.models == ["model-4h", "model-3.8f", "model-flash"])

        // Mid-stream partial emission must NEVER switch to fallback mid-sentence.
        let partialTrace = TextTrace()
        do {
            _ = try await StoryModelTransport.runWithFallbacks(
                primary: primaryText, role: .chat, fallbacks: [b1Text], body: textBody, onPartial: { _ in }
            ) { cfg, _, onPartial in
                await partialTrace.record(cfg.model)
                await onPartial("已吐出半句正文")
                throw StoryModelTransportError.http(503)
            }
            Issue.record("Expected mid-stream error without fallback")
        } catch StoryModelTransportError.http(503) {}
        #expect(await partialTrace.models == ["model-4h"])

        // 3. Image fallback on HTTP 400 (primary 400 -> backup1 503 -> backup2 200).
        let imgPrimaryURL = try #require(URL(string: "https://img-primary.invalid/v1/images/generations"))
        let imgB1URL = try #require(URL(string: "https://img-b1.invalid/v1/images/generations"))
        let imgB2URL = try #require(URL(string: "https://img-b2.invalid/v1/images/generations"))
        let imgPrimary = StoryImageModelConfiguration(endpoint: imgPrimaryURL, model: "gpt-image-primary")
        let imgB1 = StoryModelVault.FallbackImageRoute(id: UUID(), name: "生图备用1", configuration: .init(endpoint: imgB1URL, model: "flux-b1"), apiKey: "")
        let imgB2 = StoryModelVault.FallbackImageRoute(id: UUID(), name: "生图备用2", configuration: .init(endpoint: imgB2URL, model: "imagen-b2"), apiKey: "")
        let imgTrace = TextTrace()
        let imgDelivered = try await StoryImageGenerator.generateImageWithFallback(
            prompt: "红衣体修女子站在青石演武台边，高马尾在午后斜阳中扬起。",
            configuration: imgPrimary,
            fallbackRoutes: [imgB1, imgB2],
            allow400Fallback: true,
            allowArtistic400Retry: false
        ) { request in
            let body = try #require(request.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let model = try #require(json["model"] as? String)
            await imgTrace.record(model)
            if model == "gpt-image-primary" { throw StoryModelTransportError.http(400) }
            if model == "flux-b1" { throw StoryModelTransportError.http(503) }
            return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
        }
        #expect(imgDelivered.imageData == Data([0, 255, 1]))
        #expect(await imgTrace.models == ["gpt-image-primary", "flux-b1", "imagen-b2"])

        // 4. Zero-OOC artistic 400 reframing retry when no fallback image route is configured.
        let originalPrompt = "赛博雨夜高架桥上，身着修身机能风衣的银发女特工持械对峙。"
        actor PromptTrace {
            var prompts: [String] = []
            func record(_ p: String) { prompts.append(p) }
        }
        let promptTrace = PromptTrace()
        let retried = try await StoryImageGenerator.generateImageWithFallback(
            prompt: originalPrompt,
            configuration: imgPrimary,
            fallbackRoutes: [],
            allow400Fallback: true,
            allowArtistic400Retry: true,
            language: .chinese
        ) { request in
            let body = try #require(request.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let sentPrompt = try #require(json["prompt"] as? String)
            await promptTrace.record(sentPrompt)
            if !StoryModelFallbackRouting.isArtisticallyReframed(sentPrompt) {
                throw StoryModelTransportError.http(400)
            }
            return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
        }
        let sentPrompts = await promptTrace.prompts
        #expect(sentPrompts.count == 2)
        #expect(sentPrompts[0] == originalPrompt)
        // Reframed prompt preserves the exact original character & outfit description (zero OOC!).
        #expect(sentPrompts[1].contains(originalPrompt) && StoryModelFallbackRouting.isArtisticallyReframed(sentPrompts[1]))
        #expect(retried.imageData == Data([0, 255, 1]))
    }
}

enum StoryMultipartRequestParser {
    struct Parsed: Sendable {
        let fields: [String: String]
        let images: [Data]
    }

    static func parse(_ request: URLRequest) throws -> Parsed {
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        let prefix = "multipart/form-data; boundary="
        #expect(contentType.hasPrefix(prefix))
        let boundary = String(contentType.dropFirst(prefix.count))
        let body = try #require(request.httpBody)
        let delimiter = Data("--\(boundary)".utf8)
        let headerSep = Data("\r\n\r\n".utf8)
        let crlf = Data("\r\n".utf8)
        var fields: [String: String] = [:]
        var images: [Data] = []
        var cursor = body.startIndex
        while let startRange = body.range(of: delimiter, in: cursor..<body.endIndex) {
            var partStart = startRange.upperBound
            if body[partStart...].starts(with: Data("--".utf8)) { break }
            if body[partStart...].starts(with: crlf) { partStart = body.index(partStart, offsetBy: 2) }
            guard let nextRange = body.range(of: delimiter, in: partStart..<body.endIndex) else { break }
            var partEnd = nextRange.lowerBound
            if body.distance(from: partStart, to: partEnd) >= 2,
               body[body.index(partEnd, offsetBy: -2)..<partEnd] == crlf {
                partEnd = body.index(partEnd, offsetBy: -2)
            }
            if let sep = body.range(of: headerSep, in: partStart..<partEnd) {
                let headerText = String(decoding: body[partStart..<sep.lowerBound], as: UTF8.self)
                let content = Data(body[sep.upperBound..<partEnd])
                if let nameRange = headerText.range(of: "name=\""),
                   let endQuote = headerText[nameRange.upperBound...].firstIndex(of: "\"") {
                    let fieldName = String(headerText[nameRange.upperBound..<endQuote])
                    if fieldName == "image[]" || fieldName == "image" {
                        images.append(content)
                    } else {
                        fields[fieldName] = String(decoding: content, as: UTF8.self)
                    }
                }
            }
            cursor = nextRange.lowerBound
        }
        return Parsed(fields: fields, images: images)
    }
}
