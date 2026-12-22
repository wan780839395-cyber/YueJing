import Foundation
import Testing
@testable import ReaderDomain

struct StoryBuild82RegressionTests {
    @Test func castBarrierReleasesWhenQueuedAnalysisCancelledBeforeWorkerStarts() async {
        let sessionID = UUID()
        let barrier = StoryCastIndexingBarrier.shared
        let token = barrier.begin(sessionID: sessionID, turn: 4)
        #expect(barrier.isRunning(sessionID: sessionID, turn: 4))

        var host = StoryPluginHost()
        // Block the automatic queue with an earlier long-sleeping task so the second task
        // is cancelled before its worker closure ever begins executing.
        host.enqueueAnalysis(sessionID: sessionID, automatic: true) {
            try? await Task.sleep(for: .seconds(10))
            return nil
        }
        host.enqueueAnalysis(sessionID: sessionID, automatic: true, onFinish: {
            barrier.end(sessionID: sessionID, turn: 4, token: token)
        }) {
            return nil
        }
        host.invalidateAnalyses(sessionID: sessionID)
        await barrier.waitIfRunning(sessionID: sessionID, turn: 4, maxWaitSeconds: 2)
        #expect(!barrier.isRunning(sessionID: sessionID, turn: 4))
    }

    @Test func crossProtocolTextFallbackRewritesCanonicalChatBodyForBackupRoute() async throws {
        let geminiPrimary = StoryModelConfiguration(
            endpoint: try #require(URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")),
            model: "gemini-2.5-pro",
            runtime: .init(protocolSettings: .init(kind: .gemini))
        )
        let openAIBackup = StoryModelVault.FallbackTextRoute(
            id: UUID(),
            name: "OpenAI Backup",
            configuration: StoryModelConfiguration(
                endpoint: try #require(URL(string: "https://backup.invalid/v1/chat/completions")),
                model: "gpt-4o-mini",
                runtime: .init(protocolSettings: .init(kind: .chat))
            )
        )
        let geminiBody = try JSONSerialization.data(withJSONObject: [
            "contents": [["role": "user", "parts": [["text": "继续故事"]]]]
        ])
        let canonicalChat = try JSONSerialization.data(withJSONObject: [
            "model": "gemini-2.5-pro",
            "messages": [["role": "user", "content": "继续故事"]]
        ])
        actor Capture {
            var bodies: [(String, Data)] = []
            func add(_ model: String, _ data: Data) {
                bodies.append((model, data))
            }
            func all() -> [(String, Data)] { bodies }
        }
        let capture = Capture()
        let reply = try await StoryModelTransport.runWithFallbacks(
            primary: geminiPrimary,
            role: .chat,
            fallbacks: [openAIBackup],
            body: geminiBody,
            fallbackChatBody: canonicalChat,
            useCooldown: false,
            onPartial: { _ in }
        ) { config, wireBody, _ in
            await capture.add(config.model, wireBody)
            if config.model == "gemini-2.5-pro" {
                throw StoryModelConnectionError.timeout
            }
            return "backup-ok"
        }
        #expect(reply == "backup-ok")
        let recorded = await capture.all()
        #expect(recorded.count == 2)
        let firstJSON = (try? JSONSerialization.jsonObject(with: recorded[0].1) as? [String: Any]) ?? [:]
        let secondJSON = (try? JSONSerialization.jsonObject(with: recorded[1].1) as? [String: Any]) ?? [:]
        #expect(firstJSON["contents"] != nil)
        #expect(recorded[1].0 == "gpt-4o-mini")
        #expect(secondJSON["model"] as? String == "gpt-4o-mini")
        #expect(secondJSON["messages"] != nil)
        #expect(secondJSON["contents"] == nil)
    }

    @Test func automaticFirstPortraitBackupRoutePassesAdmissionAfterPrimaryAttempt() throws {
        let suite = "yuejing.test.build82.portrait.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionID = UUID()
        StoryImageRuntimeSettings.setAutoPortraitEnabled(true, defaults: defaults)
        var sheet = StoryCharacterVisualSheet(name: "沈盈", isProtagonist: false)
        sheet.dossier.firstSeenTurn = 1
        sheet.dossier.gender = "女"
        sheet.appearanceTokens = "古铜色肌肤、乌黑高马尾的体修师姐"
        sheet.outfitTokens = "火红束腰短褶与高开叉红裙"
        sheet.portrait.firstRequest = .pending
        sheet.portrait.pendingSessionID = sessionID
        StoryCharacterVisualStore.save([sheet], sessionID: sessionID, defaults: defaults)

        let wasStored = try StoryCharacterVisualStore.beginPortrait(
            sheet, sessionID: sessionID, profile: nil, stylePreset: nil, automatic: true, defaults: defaults
        )
        defer { StoryCharacterVisualStore.endPortrait(sheet, sessionID: sessionID) }

        // Primary candidate passes initial admission and marks firstRequest = .attempted.
        try StoryCharacterVisualStore.checkPortraitAdmission(
            sheet, sessionID: sessionID, profile: nil, stylePreset: nil, wasStored: wasStored, automatic: true, defaults: defaults
        )
        try StoryCharacterVisualStore.willSendPortrait(
            sheet, sessionID: sessionID, profile: nil, stylePreset: nil, wasStored: wasStored, automatic: true, turn: 1, defaults: defaults
        )

        // Without allowAttemptedFallback, a second first-portrait attempt is rejected.
        #expect(throws: CancellationError.self) {
            try StoryCharacterVisualStore.checkPortraitAdmission(
                sheet, sessionID: sessionID, profile: nil, stylePreset: nil, wasStored: wasStored, automatic: true, defaults: defaults
            )
        }
        // Within the same reservation, backup image route with allowAttemptedFallback succeeds.
        try StoryCharacterVisualStore.checkPortraitAdmission(
            sheet, sessionID: sessionID, profile: nil, stylePreset: nil, wasStored: wasStored,
            automatic: true, allowAttemptedFallback: true, defaults: defaults
        )
        try StoryCharacterVisualStore.willSendPortrait(
            sheet, sessionID: sessionID, profile: nil, stylePreset: nil, wasStored: wasStored,
            automatic: true, turn: 1, allowAttemptedFallback: true, defaults: defaults
        )
    }

    @Test func discoverySlotRunsEvenWhenHopOneFindsZeroMatches() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("discovery_zero_hop1.txt")
        let fullText = [
            "第一章 学院大门",
            "北辰书院钟声回荡，广场石阶上人来人往。",
            "第二章 远方星光",
            "极北观星台的占星师苏清婉传闻即将南下中州，携星纹罗盘查探灵气异动。"
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        // Open-ended action matches zero Hop-1 keywords in the book, yet Discovery Slot still surfaces 苏清婉.
        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "随便出门转转晒晒太阳",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .guarded),
            priorityEntityGroups: [],
            knownCanonRoles: ["苏清婉"],
            deceasedNames: [],
            discoveryRoles: ["苏清婉"],
            discoveryTurnSeed: 0,
            allowDiscovery: true,
            horizonSegmentIndex: 0
        )
        let discovery = try #require(hits.first(where: { $0.isDiscovery }))
        #expect(discovery.text.contains("苏清婉"))
    }

    @Test func stageSummaryHorizonSignalDoesNotDoubleAdvanceOrDoubleCountSilence() throws {
        let suite = "yuejing.test.build82.horizon.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionID = UUID()
        StoryDivergenceStore.save(
            StoryDivergenceProfile(
                horizon: StoryCanonHorizonState(
                    pace: .dynamic,
                    chapterIndex: 0,
                    segmentIndex: 2,
                    paused: false,
                    lastAdvancedTurn: 5,
                    turnsWithoutCanonTouch: 1,
                    lastObservedLocation: "演武场",
                    lastChapterTitle: "第一章"
                )
            ),
            sessionID: sessionID,
            defaults: defaults
        )

        // Stage summary publishing "hold" for turn 5 must NOT increment turnsWithoutCanonTouch again.
        let holdPub = StoryAnalysisPublication(
            destination: .init(defaults: defaults),
            delta: nil,
            visuals: [],
            canonHorizonSignal: "hold",
            allowCanonSandbox: true
        )
        holdPub.publish(sessionID: sessionID, sequence: 5)
        let afterHold = StoryDivergenceStore.load(sessionID: sessionID, defaults: defaults).effectiveHorizon
        #expect(afterHold.segmentIndex == 2)
        #expect(afterHold.turnsWithoutCanonTouch == 1)

        // Stage summary publishing "advance" for turn 5 (already advanced at turn 5) must NOT double-advance!
        let sameTurnAdvance = StoryAnalysisPublication(
            destination: .init(defaults: defaults),
            delta: nil,
            visuals: [],
            canonHorizonSignal: "advance",
            allowCanonSandbox: true
        )
        sameTurnAdvance.publish(sessionID: sessionID, sequence: 5)
        let afterSameTurn = StoryDivergenceStore.load(sessionID: sessionID, defaults: defaults).effectiveHorizon
        #expect(afterSameTurn.segmentIndex == 2)

        // Stage summary publishing "advance" for a newer turn (turn 6 > lastAdvancedTurn 5) advances once.
        let nextTurnAdvance = StoryAnalysisPublication(
            destination: .init(defaults: defaults),
            delta: nil,
            visuals: [],
            canonHorizonSignal: "advance",
            allowCanonSandbox: true
        )
        nextTurnAdvance.publish(sessionID: sessionID, sequence: 6)
        let afterNextTurn = StoryDivergenceStore.load(sessionID: sessionID, defaults: defaults).effectiveHorizon
        #expect(afterNextTurn.segmentIndex == 3)
        #expect(afterNextTurn.lastAdvancedTurn == 6)
        #expect(afterNextTurn.turnsWithoutCanonTouch == 0)
    }

    @Test func castReviewAcceptsEmptyStringIDAndUpdatesPresentCharactersOnRealNameReveal() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true

        var hero = StoryCharacterVisualSheet(name: "月", isProtagonist: true)
        hero.dossier.firstSeenTurn = 0

        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        func makeRequest(_ frame: StoryWorldFrame, _ cast: [StoryCharacterVisualSheet]) throws -> StoryWorldRequest {
            let job = try #require(StoryWorldInference.jobs(settings: settings, frame: frame, people: cast).first)
            let turn = StoryTurn(id: UUID(), sequence: frame.cursor.turn, action: "继续", narration: "正文不外带")
            return try StoryWorldInference.prepare(
                work: job, sessionID: UUID(),
                configuration: .init(endpoint: endpoint, model: "offline"),
                settings: settings, automatic: true,
                frame: frame, turn: turn, revision: 0, sheets: cast
            )
        }

        let prose1 = "树荫下站着一名白衣如雪的年轻女祭司，她轻声向你颔首致意。"
        let stage1 = try StorySceneRecorder.parse(text: prose1, sheets: [hero], settings: settings)
        var frame1 = StoryWorldFrame(turn: 1, prior: nil, stage: stage1, source: nil, settings: settings)
        let req1 = try makeRequest(frame1, [hero])
        // LLM emits `"id": ""` for a newly created character: must NOT be silently dropped!
        let reply1 = """
        {"cast":[
            {"id":"","name":"白衣女祭司","named":false,"importance":"major","present":true,"kind":"person",
             "evidence":"树荫下站着一名白衣如雪的年轻女祭司，她轻声向你颔首致意。",
             "fields":{"gender":"女","appearance":"浅亚麻色长发的清冷女祭司","outfit":"雪白祭袍"}}
        ]}
        """
        let res1 = try StoryWorldInference.mergeAutomatic(reply1, for: req1, frame: &frame1, current: [hero])
        let priestess = try #require(res1.delta.sheets.first(where: { $0.name == "白衣女祭司" }))
        #expect((frame1.state.present ?? []).contains("白衣女祭司"))

        // Turn 2: real name revealed ("洛晴薇") while still present -> frame.state.present replaces old title with "洛晴薇".
        let prose2 = "白衣女祭司微微一笑：“在下洛晴薇，添为星辰神殿祭司。”"
        let stage2 = try StorySceneRecorder.parse(text: prose2, sheets: res1.delta.sheets, settings: settings)
        var frame2 = StoryWorldFrame(turn: 2, prior: frame1, stage: stage2, source: nil, settings: settings)
        frame2.state.present = ["白衣女祭司"]
        let req2 = try makeRequest(frame2, res1.delta.sheets)
        let reply2 = """
        {"cast":[
            {"id":"\(priestess.id.uuidString)","name":"洛晴薇","named":true,"importance":"major","present":true,"kind":"person",
             "aliases":["白衣女祭司"],
             "evidence":"白衣女祭司微微一笑：“在下洛晴薇，添为星辰神殿祭司。”",
             "fields":{"roleTag":"星辰神殿祭司"}}
        ]}
        """
        let res2 = try StoryWorldInference.mergeAutomatic(reply2, for: req2, frame: &frame2, current: res1.delta.sheets)
        let upgraded = try #require(res2.delta.sheets.first(where: { $0.id == priestess.id }))
        #expect(upgraded.name == "洛晴薇")
        #expect((frame2.state.present ?? []).contains("洛晴薇"))
        #expect(!(frame2.state.present ?? []).contains("白衣女祭司"))
    }
}
