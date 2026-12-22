import Foundation
import Testing
@testable import ReaderDomain

struct StorySceneContinuityTests {
    private struct Scene {
        let suite: String
        let defaults: UserDefaults
        let root: URL
        let session: StorySession
        var id: UUID { session.id }

        init() throws {
            let label = UUID().uuidString
            suite = label
            defaults = try #require(UserDefaults(suiteName:label))
            root = FileManager.default.temporaryDirectory.appendingPathComponent(label, isDirectory:true)
            session = StorySession(id:UUID(),bookID:"test",versionID:"v",bookTitle:"远行",roleKind:.original,roleName:"陆欢",
                                   premise:"",opening:"",presetID:nil,createdAt:Date())
        }
        func reset() {
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
        }
        func save(_ prose: String, at turn: Int, raw: String? = nil, variables: [String:String] = [:]) throws -> StoryTurn {
            let row = StoryTurn(id:UUID(),sequence:turn,action:"继续",narration:prose)
            _ = try StoryWorldProcessor.record(session:session,turn:row,raw:raw,variables:variables,
                excludedTags:[],settings:.load(defaults:defaults),defaults:defaults,root:root)
            return row
        }
        func shot(_ row: StoryTurn, index: Int, offset: Int = 0, text: String = "林月黑发") -> (String,[String]) {
            let scene = StorySceneContinuity.shot(sessionID:id,source:.init(turn:row),imageIndex:index,
                                                   prompt:text,offset:offset,defaults:defaults,root:root)
            let result = StoryCharacterVisualStore.resolveSceneVisualContext(for:text,sheets:scene.sheets)
            return (result.consistency.prompt + scene.context,result.referenceImagePaths)
        }
        func load() -> [StoryCharacterVisualSheet] { StoryCharacterVisualStore.load(sessionID:id,defaults:defaults) }
        func prepare() {
            var person = StoryCharacterVisualSheet(name:"林月",aliases:["Lian"],appearanceTokens:"黑发，眼角小痣",
                outfitTokens:"白裙",referenceImagePath:"/test/portrait.png")
            person.dossier.gender = "女性"
            person.dossier.age = "二十九岁"
            person.dossier.hairColor = "黑发"
            StoryCharacterVisualStore.save([person],sessionID:id,defaults:defaults)
        }
    }

    @Test func threeMomentsKeepOneFaceAndReplaceOnlyTheObservedAttribute() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        let turn = try f.save("""
        林月黑发。
        [img: 林月黑发]
        林月的青丝渐渐变白。
        [img: 林月黑发]
        林月一夜白头。
        [img: 林月黑发]
        """,at:1)
        let first = f.shot(turn,index:0)
        let middle = f.shot(turn,index:1)
        let last = f.shot(turn,index:2)
        #expect(first.0.contains("黑发") && !first.0.contains("白发"))
        #expect(middle.0.contains("青丝渐白") && !middle.0.contains("黑发") && !middle.0.contains("渐白渐白"))
        #expect(last.0.contains("白发") && !last.0.contains("黑发") && !last.0.contains("渐白"))
        #expect(last.0.contains("眼角小痣"))
        #expect(first.1.count == 1 && first.1 == middle.1 && last.1 == first.1)
        #expect(f.shot(turn,index:2,offset:-2).0 == first.0)
        #expect(f.shot(turn,index:3).1.isEmpty && f.shot(turn,index:-1).1.isEmpty)
        #expect(StorySceneContinuity.moment(sessionID:f.id,source:.init(turn:turn),imageIndex:1,offset:1,
            defaults:f.defaults,root:f.root) == "林月一夜白头。")
        let current = try #require(f.load().first)
        #expect(current.portrait.firstRequest == nil && current.bodyIdentity == nil && !current.portraitNeedsConsent)
    }

    @Test func adoptedPhotosFollowTheCorrectTurnAndBranchOnTheImageWire() async throws {
        let f = try Scene()
        defer { f.reset() }
        let original = try EPUBTestSupport.pngData(width:7,height:9)
        let replacement = try EPUBTestSupport.pngData(width:9,height:12)
        let url = f.root.appendingPathComponent("original.png")
        try FileManager.default.createDirectory(at:f.root,withIntermediateDirectories:true)
        try original.write(to:url)
        var person = StoryCharacterVisualSheet(name:"林月",appearanceTokens:"黑发",referenceImagePath:url.path)
        person.dossier.gender = "女性"
        person.dossier.age = "二十九岁"
        person.dossier.hairColor = "黑发"
        StoryCharacterVisualStore.save([person],sessionID:f.id,defaults:f.defaults)
        let start = try f.save("林月归来。\n[img: 林月]",at:1)
        let forkPoint = try #require(StoryWorldJournal.head(f.id,defaults:f.defaults))
        let change = try f.save("林月一夜白头。\n[img: 林月]",at:2)
        let prior = try #require(f.load().first)
        #expect(prior.portraitDisplayPath == url.path && prior.portrait.firstRequest == nil)
        let pending = try await StoryImageGenerator.importPortraitCandidate(data:replacement,sheet:prior,
            sessionID:f.id,turn:2,directory:f.root,defaults:f.defaults)
        #expect(pending.portraitDisplayPath == url.path)
        let chosen = try StoryCharacterVisualStore.applyPortrait(.adoptCandidate,to:pending,sessionID:f.id,turn:2,defaults:f.defaults)
        let old = try #require(chosen.portrait.history.first { $0.path == url.path })
        let fork = UUID()
        try StoryWorldJournal.clone(from:f.id,to:fork,through:1,root:f.root)
        StoryCharacterVisualStore.clone(from:f.id,to:fork,maxTurnIndex:1,defaults:f.defaults)
        StoryWorldJournal.publish(forkPoint,sessionID:fork,defaults:f.defaults)
        let last = try f.save("林月停下。\n[img: 林月]",at:3)
        let live = try #require(f.load().first)
        _ = try StoryCharacterVisualStore.applyPortrait(.restore(old.id),to:live,sessionID:f.id,turn:3,defaults:f.defaults)
        let endpoint = try #require(URL(string:"https://fixture.invalid/v1/images/generations"))
        for (branch,row,expected,hair) in [(f.id,start,original,"黑发"),(fork,start,original,"黑发"),
                                           (f.id,change,replacement,"白发"),(f.id,last,original,"白发")] {
            let base = "黑发男子林月。"
            let shot = StorySceneContinuity.shot(sessionID:branch,source:.init(turn:row),imageIndex:0,prompt:base,
                                                 defaults:f.defaults,root:f.root)
            let plan = try StoryCinemaShot.plan(base:base,retake:.init(),style:.builtInPresets[0],genre:.general,
                frame:.init(sheets:shot.sheets,context:shot.context),cinema:.init(),size:"1024x1024",defaults:f.defaults)
            let rendered = try await StoryCinemaShot.submit(plan,base:base,retake:.init(),
                configuration:.init(endpoint:endpoint,model:"fixture"),automatic:false,sessionID:branch,
                turn:row.sequence,preflight:{},fetch:{ request in
                    #expect(request.url?.path.hasSuffix("/v1/images/edits") == true)
                    let parsed = try StoryMultipartRequestParser.parse(request)
                    let prompt = try #require(parsed.fields["prompt"])
                    #expect(prompt.contains(hair) && prompt.contains("女性") && !prompt.contains("男子"))
                    if hair == "白发" { #expect(!prompt.contains("黑发")) }
                    #expect(parsed.images == [expected])
                    return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
                })
            #expect(rendered.take.receipt.sent == 1)
        }
    }

    @Test func completeBodyReplacementDetachesOnlyAfterTheCorrectShot() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        let first = try f.save("林月换上一袭蓝裙。\n[img: 林月白裙]",at:1)
        let next = try f.save("林月看着镜子。\n[img: 林月黑发]\n林月彻底换了一具新身体。\n[img: 林月]",at:2)
        let old = f.shot(first,index:0,text:"林月白裙")
        #expect(!old.0.contains("白裙") && old.0.contains("蓝裙") && old.1.count == 1)
        #expect(f.shot(next,index:0).1 == old.1)
        let new = f.shot(next,index:1,text:"林月")
        #expect(!new.0.contains("眼角小痣") && new.1.isEmpty)
        let person = try #require(f.load().first)
        #expect(person.portraitNeedsConsent && person.portraitRequiresApproval && !person.canStartFirstPortrait)
        #expect(person.dossier.gender.isEmpty && person.dossier.age.isEmpty && person.referenceImagePath != nil)
        let another = try Scene()
        defer { another.reset() }
        another.prepare()
        let early = try another.save("[img: 林月]林月彻底换了一具新身体。[img: 林月]",at:1)
        #expect(another.shot(early,index:0,text:"林月").1.count == 1)
        #expect(another.shot(early,index:1,text:"林月").1.isEmpty)
        let body = try #require(another.load().first?.bodyIdentity)
        _ = try another.save("林月彻底换了一具新身体。",at:2)
        #expect(another.load().first?.bodyIdentity == body)
        #expect(StoryCharacterVisualStore.portraitCandidates(sessionID:f.id,profile:nil,stylePreset:nil,defaults:f.defaults).isEmpty)
    }

    @Test func declinedRumorsDisguisesAndKnownRelativesNeverRotateTheReference() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        _ = try f.save("""
        林月的妹妹已经离世。林月看见别人彻底换了一具新身体。她想易容。
        <scene>{"people":[{"name":"林月","gender":"男性","age":"七十","apparentAge":"十八岁","hairColor":"白发","marks":"眉间疤","outfit":"战损蓝袍","life":"rumoredDead"}]}</scene>
        """,at:1)
        let person = try #require(f.load().first)
        #expect(person.dossier.life == .rumoredDead && person.dossier.gender == "女性" && person.dossier.age == "二十九岁")
        #expect(person.dossier.apparentAge == "十八岁" && person.dossier.hairColor == "白发")
        #expect(person.portraitDisplayPath != nil && person.bodyIdentity == nil && person.portrait.firstRequest == nil)
        let prompt = StoryCharacterVisualStore.resolveSceneVisualContext(
            for:"Lian, a 50-year-old man with black hair, walks beside a man with black hair",sheets:[person])
        #expect(!prompt.consistency.prompt.contains("50-year-old") && prompt.consistency.prompt.contains("十八岁"))
        #expect(prompt.consistency.prompt.contains("beside a man with black hair"))
        #expect(prompt.consistency.prompt.contains("白发"))
        let named = StoryAppearance.correct("A black-haired man named Lian beside a black-haired man",matching:[person])
        #expect(named.contains("白发") && named.contains("woman named") && named.hasSuffix("beside a black-haired man"))
        let line = StoryAppearance.correct("50岁的黑发男子林月的妹妹是20岁的黑发女子。",matching:[person])
        #expect(line.contains("十八岁") && line.contains("白发") && !line.contains("男子"))
        #expect(line.hasSuffix("林月的妹妹是20岁的黑发女子。"))
        let other = StoryCharacterVisualSheet(name:"周同",appearanceTokens:"赤发")
        let split = StoryAppearance.correct("周同在旁，黑发男子林月抬头。",matching:[person,other])
        #expect(split.contains("白发") && !split.contains("黑发"))
        for scene in [
            "林月和黑发男子并肩站着。",
            "林月女扮男装，与黑发男修并肩而行。",
            "林月与一位50岁的黑发男子并肩而行。",
            "林月遇见一位黑发男子。",
            "Lian meets a black-haired man.",
            "Lian walks side by side with a black-haired man.",
            "Lian walks with a black-haired companion."
        ] {
            #expect(StoryAppearance.correct(scene, matching: [person]) == scene)
        }
        let encounter = StoryAppearance.correct("黑发男子林月遇见黑发男子。", matching: [person])
        #expect(encounter == "白发女子林月遇见黑发男子。")
        let labeled = StoryAppearance.correct("林月，性别：男，黑发男修。", matching: [person])
        #expect(labeled == "林月，性别：女，白发女修。")
        var man = person
        man.dossier.gender = "男"
        let appearance = StoryAppearance.identityTraits("性別為女，sex=f；女修，男扮女装", dossier: man.dossier, separateOutfit: false)
        #expect(appearance == "性別為男，sex=M；男修，男扮女装")
        let own = StoryAppearance.correct("林月和她的黑发入镜。", matching: [person])
        #expect(own == "林月和她的白发入镜。")
        let together = StoryAppearance.correct("Lian with black hair meets a black-haired man.", matching: [person])
        #expect(together == "Lian with 白发 meets a black-haired man.")
        var mixed = person
        mixed.appearanceTokens = "50岁黑发男子，眼角小痣，身穿白裙"
        mixed.dossier.face = "黑发，眼角小痣"
        let applied = StoryCharacterVisualStore.applyConsistency(to:"林月白裙", sheets:[mixed]).prompt
        let portrait = StoryImageGenerator.characterPortraitPrompt(for:mixed,stylePrompt:"")
        for result in [applied, portrait] {
            #expect(result.contains("蓝袍") && result.contains("白发") && result.contains("眼角小痣"))
            #expect(!result.contains("白裙") && !result.contains("黑发") && !result.contains("男子"))
        }
    }

    @Test func repeatedShotPreparationPreservesTheWholeConfirmedDescription() {
        var person = StoryCharacterVisualSheet(name: "林月", outfitTokens: "破损的白裙")
        person.outfitConfirmedTurn = 2
        person.dossier.apparentAge = "约二十岁"
        person.dossier.eyeColor = "浅绿眼睛"
        for hair in ["永久白发", "浅金色卷发", "黑发间掺了几缕白发"] {
            person.dossier.hairColor = hair
            let wanted = "林月，约二十岁，\(hair)，浅绿眼睛，破损的白裙，镜中也是\(hair)。"
            var prompt = "林月，约二十岁，\(hair)，浅绿眼睛，破损的白裙，镜中也是红发。"
            for _ in 0..<3 {
                prompt = StoryAppearance.correct(prompt, matching: [person])
                #expect(prompt == wanted)
            }
            let saved = StoryAppearance.updating("左颊梨涡，" + hair, with: hair, dossier: person.dossier)
            #expect(saved == "左颊梨涡，" + hair)
        }
    }

    @Test func closedSummarySurvivesSourceRegexWhilePluginValuesWinWithoutMutation() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        let source = """
        <think>林月确认离世。</think>
        林月归来。
        <summary>
        - 【时空与在场】：三月初六午后/小雨，落霞峰，陆欢、林月。
        - 【本轮事件链】：师门重逢。
        - 【当前状态快照】：林月：身穿青衫，发色：白发
        - 【定格与伏笔】：她笑了；伏笔：隐藏的密信
        </summary>
        """
        let values = ["stat_data":#"{"世界":{"地点":"云港","天气":"大雪"},"角色":{"陌生人":{"生死":"确认离世"}}}"#]
        _ = try f.save("林月归来。",at:1,raw:source,variables:values)
        let frame = try #require(StoryWorldJournal.latest(f.id,defaults:f.defaults,root:f.root))
        #expect(frame.stage.tags == ["summary"] && frame.stage.location == "云港" && frame.stage.weather == "大雪")
        #expect(frame.stage.present == ["陆欢","林月"])
        #expect(frame.stage.closing == "她笑了" && frame.stage.paragraphs == ["林月归来。"])
        #expect(f.load().first(where: { $0.name == "林月" })?.outfitTokens == "青衫")
        #expect(!f.load().contains { $0.name == "陌生人" || $0.dossier.life == .deceased })
        #expect(values["stat_data"]?.contains("陌生人") == true)
        let skipped = try StorySceneRecorder.parse(text:"正文",raw:source,sheets:f.load(),excluding:["summary"])
        #expect(skipped.tags.isEmpty && skipped.changes.isEmpty)
    }

    @Test func aLateAppearanceAloneFinishesTheFirstPortraitWithoutArmingTheBackCatalogue() throws {
        let f = try Scene()
        defer { f.reset() }
        let person = StoryCharacterVisualSheet(name: "林月", roleTag: "配角")
        var old = StoryCharacterVisualSheet(name: "旧友", appearanceTokens: "卷发")
        old.dossier.gender = "男"
        old.dossier.age = "二十岁"
        StoryImageRuntimeSettings.setAutoPortraitEnabled(true, defaults: f.defaults)
        StoryCharacterVisualStore.save([person, old], sessionID: f.id, defaults: f.defaults)
        func candidates() -> [UUID] {
            StoryCharacterVisualStore.portraitCandidates(sessionID: f.id, profile: nil,
                                                         stylePreset: nil, defaults: f.defaults).map(\.id)
        }
        _ = try f.save(#"<scene>{"people":[{"name":"林月","mood":"平静"}]}</scene>"#, at: 1)
        #expect(candidates().isEmpty)
        _ = try f.save(#"<scene>{"people":[{"name":"林月","appearance":"左颊梨涡"}]}</scene>"#, at: 2)
        #expect(candidates() == [person.id])
        #expect(f.load().first { $0.id == old.id } == old)
        _ = try f.save("林月一夜白头，换上蓝裙。", at: 3)
        let updated = try #require(f.load().first { $0.id == person.id })
        #expect(updated.dossier.hairColor == "白发" && updated.outfitTokens == "蓝裙")
        #expect(updated.bodyIdentity == nil && candidates() == [person.id])
    }

    @Test func repeatedPluginIdentityDoesNotMultiplyPeopleOrRotateBodies() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        var settings = StoryWorldSettings()
        settings.extraction.variables = "cast=people"
        settings.save(defaults:f.defaults)
        let values = ["cast":#"[{"name":"林月","id":"second","newIdentity":true,"isKnown":true,"gender":"女性","age":26,"face":"狐狸眼","presence":"present"}]"#]
        for i in 1...3 { _ = try f.save("两人见面。",at:i,variables:values) }
        #expect(f.load().filter { $0.name == "林月" }.count == 2)
        #expect(StoryCharacterVisualStore.matchedSheets(for:"林月",in:f.load()).isEmpty)
        #expect(StoryCharacterVisualStore.matchedSheets(for:"Lian",in:f.load()).count == 1)
        let swap = ["cast":#"[{"name":"林月","id":"second","newIdentity":true,"newBody":true,"isKnown":true}]"#]
        _ = try f.save("变化已发生。",at:4,variables:swap)
        let identity = try #require(f.load().first(where: { $0.sceneIdentityKey != nil })?.bodyIdentity)
        _ = try f.save("风起。",at:5,variables:swap)
        #expect(f.load().first(where: { $0.sceneIdentityKey != nil })?.bodyIdentity == identity)

        // The public list names only the new actor. A roster with an older
        // namesake must behave just like an otherwise empty roster here.
        let newcomer = ["cast":#"[{"name":"林月","id":"visitor","newIdentity":true,"gender":"女性"}]"#]
        let scene = #"<scene>{"present":["林月"]}</scene>"#
        let older = try #require(f.load().first(where: { $0.name == "林月" && $0.sceneIdentityKey == nil }))
        let rosters: [[StoryCharacterVisualSheet]] = [[], [older]]
        for original in rosters {
            var people = original
            var visitorID: UUID?
            for turn in 6...8 {
                let stage = try StorySceneRecorder.parse(text:scene,sheets:people,variables:newcomer,settings:settings)
                people = StorySceneCast.apply(stage,to:people,turn:turn,settings:settings).sheets
                #expect(people.count == original.count + 1)
                #expect(people.filter { $0.sceneIdentityKey == nil } == original)
                let visitor = try #require(people.first(where: { $0.sceneIdentityKey != nil }))
                if let visitorID { #expect(visitor.id == visitorID) }
                visitorID = visitor.id
                #expect(visitor.dossier.presence == .present && visitor.dossier.gender == "女性")
            }
        }
    }

    @Test func archivePrefixAndDirectorAttachmentsRetainActualMomentWithoutFutureLeak() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        let raw = try f.save("林月黑发。\n林月一夜白头。",at:1)
        let illustrated = StoryTurn(id:raw.id,sequence:1,action:raw.action,narration:"林月黑发。\n[img: 林月黑发]\n林月一夜白头。\n[img: 林月黑发]")
        StoryWorldJournal.associate(illustrated,with:raw,sessionID:f.id,defaults:f.defaults,root:f.root)
        #expect(f.shot(illustrated,index:0).0.contains("黑发"))
        #expect(!f.shot(illustrated,index:1).0.contains("黑发"))
        let prefix = StoryWorldJournal.head(f.id,defaults:f.defaults)
        _ = try f.save("林月彻底换了一具新身体。<scene>{\"location\":\"未来\"}</scene>",at:2)
        let fork = UUID()
        try StoryWorldJournal.clone(from:f.id,to:fork,through:1,root:f.root)
        StoryCharacterVisualStore.clone(from:f.id,to:fork,maxTurnIndex:1,defaults:f.defaults)
        StoryWorldJournal.publish(prefix,sessionID:fork,defaults:f.defaults)
        let copy = StoryTurn(id:UUID(),sequence:1,action:illustrated.action,narration:illustrated.narration)
        StoryWorldJournal.clear(f.id,defaults:f.defaults,root:f.root)
        let shot = StorySceneContinuity.shot(sessionID:fork,source:.init(turn:copy),imageIndex:1,prompt:"林月",defaults:f.defaults,root:f.root)
        #expect(shot.sheets.first?.dossier.hairColor == "白发" && !shot.context.contains("未来"))
        #expect(shot.sheets.first?.bodyIdentity == nil && shot.sheets.first?.portraitDisplayPath != nil)
        let stale = StoryTurn(id:copy.id,sequence:1,action:copy.action,narration:"不同内容")
        let refused = StorySceneContinuity.shot(sessionID:fork,source:.init(turn:stale),imageIndex:1,prompt:"林月",defaults:f.defaults,root:f.root)
        #expect(refused.sheets.isEmpty)
    }

    @Test func lockedManualAnchorWinsAndLateSceneCannotUndoAnEdit() throws {
        let f = try Scene()
        defer { f.reset() }
        f.prepare()
        StoryContinuityLedgerStore.applyManualStateAnchorEdit(sessionID:f.id,effectiveTurnIndex:0,
            currentLocation:"玩家指定",defaults:f.defaults)
        let initial = f.load()
        let incoming = try StorySceneRecorder.parse(text:"林月一夜白头。",sheets:initial)
        let changes = StorySceneCast.apply(incoming,to:initial,turn:1,settings:.init())
        var replacement = try #require(initial.first)
        replacement.dossier.likes = "红茶"
        _ = try StoryCharacterVisualStore.editPerson(sessionID:f.id,expected:initial.first,replacement:replacement,turn:0,defaults:f.defaults)
        #expect(throws: StoryCharacterVisualStore.EditFailure.changed) {
            try StoryCharacterVisualStore.commitScene(changes,replacing:initial,sessionID:f.id,defaults:f.defaults)
        }
        _ = try f.save(#"<scene>{"location":"另一个地点","present":["林月"]}</scene>"#,at:1)
        #expect(StoryWorldJournal.latest(f.id,defaults:f.defaults,root:f.root)?.state.location == "玩家指定")
        #expect(f.load().first?.dossier.likes == "红茶")
    }

    @Test func laterPortraitBackfillsEarlierTurnWithoutOverwritingHistoricalPortrait() throws {
        let f = try Scene()
        defer { f.reset() }
        var sheet = StoryCharacterVisualSheet(name: "沈盈", appearanceTokens: "古铜肤色，高马尾", outfitTokens: "旧青长袍")
        sheet.dossier.gender = "女"
        sheet.dossier.firstSeenTurn = 1
        StoryCharacterVisualStore.save([sheet], sessionID: f.id, defaults: f.defaults)
        let first = try f.save("沈盈立于石阶前。\n[img: 沈盈立于石阶前]", at: 1)

        // At turn 1 there is no portrait yet.
        let beforePortrait = StorySceneContinuity.shot(sessionID: f.id, source: .init(turn: first), imageIndex: 0,
                                                       prompt: "沈盈立于石阶前", defaults: f.defaults, root: f.root)
        #expect(beforePortrait.sheets.first?.portraitDisplayPath == nil)

        // At turn 2 a portrait is generated and adopted for the same bodyIdentity.
        let portraitURL = f.root.appendingPathComponent("fangying-turn2.png")
        try EPUBTestSupport.pngData(width: 8, height: 8).write(to: portraitURL)
        let liveSheet = try #require(f.load().first)
        let withPortrait = StoryCharacterVisualStore.bindReferenceImage(
            sessionID: f.id, characterID: liveSheet.id, name: liveSheet.name,
            referenceImagePath: portraitURL.path, effectiveTurnIndex: 2, defaults: f.defaults
        )
        #expect(withPortrait.portraitDisplayPath == portraitURL.path)

        // Re-evaluating turn 1 now backfills the live portrait because turn 1 had none and bodyIdentity matches.
        let afterPortrait = StorySceneContinuity.shot(sessionID: f.id, source: .init(turn: first), imageIndex: 0,
                                                      prompt: "沈盈立于石阶前", defaults: f.defaults, root: f.root)
        #expect(afterPortrait.sheets.first?.portraitDisplayPath == portraitURL.path)

        // If the character later replaces bodies (different bodyIdentity), turn 1 must NOT borrow the new body's face.
        var replacedBody = try #require(f.load().first)
        replacedBody.bodyIdentity = UUID()
        StoryCharacterVisualStore.save([replacedBody], sessionID: f.id, defaults: f.defaults)
        let afterBodySwap = StorySceneContinuity.shot(sessionID: f.id, source: .init(turn: first), imageIndex: 0,
                                                      prompt: "沈盈立于石阶前", defaults: f.defaults, root: f.root)
        #expect(afterBodySwap.sheets.first?.portraitDisplayPath == nil)
    }
}
