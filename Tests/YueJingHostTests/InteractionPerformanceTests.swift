import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

@MainActor
struct InteractionPerformanceTests {
    private func anchor(_ offset: Int) -> ReadingAnchor {
        ReadingAnchor(bookID: "sample", versionID: "v1", rawByteOffset: offset, lineFraction: 0.25)
    }

    @Test func interactionIntervalsSeparateTransitionsAndIgnoreBackgroundTime() throws {
        var frames = InteractionFrames()
        for sample in 0...60 {
            frames.tick(Double(sample) / 60, on: .shelf)
        }
        frames.tick(1.125, on: .theater)
        frames.tick(1.175, on: .theater)
        frames.pause()
        frames.tick(100, on: .theater)
        frames.tick(100, on: .theater)
        frames.tick(.nan, on: .theater)
        frames.tick(120, on: .theater)
        let shelf = try #require(frames.pages[.shelf])
        let stage = try #require(frames.pages[.theater])
        let transition = try #require(frames.pages[.transition])
        #expect(shelf.count == 60 && shelf.slowIntervals == 0)
        #expect(abs(shelf.rate - 60) < 0.001)
        #expect(stage.count == 1 && stage.slowIntervals == 1)
        #expect(abs(stage.maximum - 0.05) < 0.0001)
        #expect(transition.count == 1 && transition.maximum == 0.125)
        #expect(frames.pages.count == 3)
    }

    @Test func manualScrollHasOneSleeperAndSavesLastAnchorAfterQuietPeriod() throws {
        let start = ContinuousClock.now
        var plan = ReaderProgressSchedule()
        var arms = 0
        for i in 0..<100 {
            if plan.enqueue(anchor(i), sequence: Int64(i), automatic: false,
                            at: start.advanced(by: .milliseconds(i * 15))) { arms += 1 }
        }
        #expect(arms == 1)
        let early = plan.takeDue(at: start.advanced(by: .milliseconds(2184)))
        let due = plan.takeDue(at: start.advanced(by: .milliseconds(2185)))
        let saved = try #require(due)
        #expect(early == nil)
        #expect(saved.sequence == 99 && !saved.automatic)
        #expect(saved.anchor == anchor(99))
        #expect(plan.latest == nil)
        let duplicate = plan.takeDue(at: start.advanced(by: .seconds(5)))
        #expect(duplicate == nil)
    }

    @Test func automaticCheckpointUsesLatestSampleWithoutSlidingAndCancelsOnExit() throws {
        let start = ContinuousClock.now
        var plan = ReaderProgressSchedule()
        let first = plan.enqueue(anchor(1), sequence: 1, automatic: false, at: start)
        let switched = plan.enqueue(anchor(2), sequence: 2, automatic: true, at: start.advanced(by: .milliseconds(500)))
        let continued = plan.enqueue(anchor(3), sequence: 3, automatic: true, at: start.advanced(by: .seconds(3)))
        #expect(first && switched && !continued)
        let early = plan.takeDue(at: start.advanced(by: .milliseconds(3499)))
        let due = plan.takeDue(at: start.advanced(by: .milliseconds(3500)))
        let sample = try #require(due)
        #expect(early == nil)
        #expect(sample.sequence == 3 && sample.automatic)
        #expect(sample.anchor == anchor(3))
        let rearm = plan.enqueue(anchor(4), sequence: 4, automatic: true, at: start.advanced(by: .seconds(4)))
        let manual = plan.enqueue(anchor(5), sequence: 5, automatic: false, at: start.advanced(by: .seconds(5)))
        #expect(rearm && manual)
        #expect(plan.latest?.deadline == start.advanced(by: .milliseconds(5700)))
        plan.cancel()
        let afterExit = plan.takeDue(at: start.advanced(by: .seconds(10)))
        #expect(afterExit == nil)
    }

    @Test func shelfSnapshotRefreshesQueriesCountsAndOrderingForSameSizeChanges() async throws {
        func book(_ id: String, _ format: LibraryBookFormat) -> LibraryBook {
            LibraryBook(id: id, title: "Same", encodingRaw: "utf8", versionID: "v1",
                        byteCount: 50, utf16Count: 30, addedAt: 12, format: format)
        }
        var one = book("one", .txt)
        let two = book("two", .epub)
        let old = LibraryShelfIndex(books: [one, two])
        #expect(old.txtCount == 1 && old.titleCounts["Same"] == 2)
        let same = await LibraryShelfIndex.replacement(for: old.books, with: [one, two])
        #expect(same == nil)
        var query = LibraryShelfQuery(order: .unread, title: " same ")
        #expect(old.results(for: query).map(\.id) == ["one", "two"])
        one.lastReadAt = 20
        let refreshed = await LibraryShelfIndex.replacement(for: old.books, with: [one, two])
        let index = try #require(refreshed)
        #expect(index.results(for: query).map(\.id) == ["two", "one"])
        #expect(index.results(for: query) == query.results(in: index.books))
        query.format = .txt
        #expect(index.results(for: query) == [one])
        query.format = .epub
        #expect(index.results(for: query) == [two])
        let removed = await LibraryShelfIndex.replacement(for: index.books, with: [two])
        #expect(removed?.txtCount == 0 && removed?.titleCounts["Same"] == 1)
        #expect(old.books.first?.lastReadAt == nil)
    }

    // This is the session worker used by the theater. Notifications can
    // overlap a slow response or arrive again after a player edits a sheet.
    @Test func portraitQueueKeepsAppearanceOrderAcrossFailureAndOverlappingEdits() async throws {
        func person(_ name: String, _ first: Int) -> StoryCharacterVisualSheet {
            var value = StoryCharacterVisualSheet(name: name)
            value.dossier.firstSeenTurn = first
            return value
        }
        // Install the app's actual subscriber before saving on a worker. Only
        // the standard store publishes, so isolate this session by UUID.
        let coordinator = StoryCharacterAutoPortraitCoordinator.shared
        let id = UUID()
        defer { StoryCharacterVisualStore.clear(sessionID: id) }
        let queue = StoryFirstPortraitQueue()
        let early = person("摆渡人", 1)
        var next = person("商人", 3), companion = person("船工", 3)
        next.firstSeenOffset = 0
        companion.firstSeenOffset = 24
        let later = person("画师", 4)
        var sequence: [String] = []
        var running = false
        let task = queue.enqueue([later, early, companion, next]) { sheet in
            #expect(!running)
            running = true
            defer { running = false }
            sequence.append(sheet.name)
            if sheet.id == early.id {
                #expect(queue.contains(next.id))
                do {
                    let edited = try await Task.detached { [original = next] in
                        try await Self.pinAndEditAppearance(original, sessionID: id)
                    }.value
                    #expect(edited.dossier.isPinned)
                    queue.enqueue([early, edited, companion]) { _ in Issue.record("Second worker started") }
                } catch {
                    Issue.record("Background person save failed: \(error)")
                }
                await Task.yield()
                return // first job ended without a saved portrait
            }
            await Task.yield()
        }
        await task.value
        #expect(sequence == ["摆渡人", "行商", "船工", "画师"])
        #expect(!queue.contains(next.id))
        let saved = try #require(StoryCharacterVisualStore.load(sessionID: id).first)
        #expect(saved.id == next.id && saved.dossier.isPinned && saved.appearanceTokens == "青衣")
        #expect(coordinator.progress(sessionID: id, id: saved.id) == nil)
        let stopped = queue.enqueue([early, later]) { _ in Issue.record("Cancelled session resumed") }
        queue.cancel()
        await stopped.value
        #expect(!queue.contains(later.id))
    }

    private nonisolated static func pinAndEditAppearance(_ original: StoryCharacterVisualSheet,
                                                         sessionID: UUID) async throws -> StoryCharacterVisualSheet {
        StoryCharacterVisualStore.save([original], sessionID: sessionID)
        return try await confirmation("Pin and appearance each publish from the storage worker", expectedCount: 2) { didSave in
            let center = NotificationCenter.default
            let observer = center.addObserver(forName: StoryCharacterVisualStore.peopleDidChange,
                                              object: nil, queue: nil) { @Sendable note in
                guard note.object as? UUID == sessionID else { return }
                didSave()
            }
            defer { center.removeObserver(observer) }
            var pinned = original
            pinned.dossier.isPinned = true
            let first = try StoryCharacterVisualStore.editPerson(sessionID: sessionID, expected: original,
                                                                   replacement: pinned, turn: 4)
            var updated = first
            updated.name = "行商"
            updated.appearanceTokens = "青衣"
            return try StoryCharacterVisualStore.editPerson(sessionID: sessionID, expected: first,
                                                             replacement: updated, turn: 4)
        }
    }

    @Test func handFanFollowsActualTravelAndReversalWithoutProjectingAnotherCard() {
        func drag(_ x: CGFloat, _ y: CGFloat = 0) -> StoryHandFanPosition {
            .init(start: 3, count: 12, step: 80, translation: CGSize(width: x, height: y))
        }
        for distance in stride(from: -480, through: 240, by: 1) {
            let value = drag(CGFloat(distance))
            #expect(abs((3 - value.center) * 80 - CGFloat(distance)) < 0.001)
            #expect(value.index == Int(value.center.rounded()))
        }
        #expect(drag(-33).index == 3 && drag(-51).index == 4)
        #expect(drag(-285).index == 7 && drag(-85).index == 4)
        #expect(drag(650).index == 0 && drag(-940).index == 11)
        #expect(drag(-42, -95).drawsCard && drag(-42, -95).index == 3)
        #expect(!drag(60, 135).drawsCard && drag(60, 135).index == 3)
        #expect(!drag(105, -70).drawsCard && drag(105, -70).index == 2)
    }

    @Test func indexedStoryTurnsPreservePositionsAndStableIDsWhenHistoryChanges() {
        let turns = [2, 5, 8].map {
            StoryTurn(id: UUID(), sequence: $0, action: "go", narration: "story")
        }
        let rows = StoryIndexedTurns(turns: turns)
        #expect(rows.map(\.offset) == [0, 1, 2])
        #expect(rows.map(\.element.id) == turns.map(\.id))
        #expect(rows.reversed().map(\.element.sequence) == [8, 5, 2])
        let trimmed = StoryIndexedTurns(turns: [turns[0], turns[2]])
        #expect(trimmed[1].offset == 1)
        #expect(trimmed[1].element.id == rows[2].element.id)
        let alternative = StoryTurn(id: UUID(), sequence: 8, action: "go", narration: "another answer")
        #expect(alternative.id != turns[2].id)
        #expect(alternative.theaterRowID == rows[2].element.theaterRowID)
        #expect(alternative.theaterRowID == trimmed[1].element.theaterRowID)
        #expect(alternative.theaterRowID != turns[1].theaterRowID)
        #expect(StoryIndexedTurns(turns: []).isEmpty)
        #expect(rows.history.map(\.offset) == [0])
        #expect(rows.tail.map(\.offset) == [1, 2])
        #expect(trimmed.history.isEmpty && trimmed.tail.count == 2)
        #expect(trimmed.tail.last?.element.theaterRowID == rows.tail.last?.element.theaterRowID)
    }

    @Test func streamProjectionSeparatesThoughtAndConcealsSplitTagsWithoutLosingProse() async throws {
        let partial = await StoryStreamingPreview.prepare("<think>未完成")
        #expect(partial?.isStreamingThinking == true)
        #expect(partial?.thinking == "未完成" && partial?.formatted == nil)
        let content = "<think>想法</think>第六章 归途\r\n雨停了。[img:cloud]\n" +
            "<YJ_MEMORY_V1>记录</YJ_MEMORY_V1>到家了。<small>选项</small><yj_re"
        let projected = await StoryStreamingPreview.prepare(content)
        let display = try #require(projected)
        #expect(display.thinking == "想法" && !display.isStreamingThinking)
        #expect(display.prose == "第六章 归途\r\n雨停了。\n到家了。")
        #expect(display.formatted?.chapterHeading == "第六章 归途")
        #expect(display.formatted?.paragraphs == ["雨停了。", "到家了。"])
        let media = await StoryStreamingPreview.prepare("İ · 🌙 [img:unfinished")
        #expect(media?.formatted?.paragraphs == ["İ · 🌙"])
    }

    @Test func streamReplacementDiscardsOldPreviewAndKeepsNewestRawTextForInterruption() async throws {
        let store = StoryStreamingStore()
        let previous = UUID()
        store.begin(actionText: "旧故事", recoverableTurnID: previous)
        store.update(narration: "旧内容")
        #expect(store.recoverableTurnID == previous)
        store.begin(actionText: "新故事")
        #expect(store.recoverableTurnID == nil)
        store.update(narration: "第一段。")
        for index in 1...120 {
            store.update(narration: "第一段。\n第\(index)段。<small>未完成")
        }
        #expect(store.latestNarration == "第一段。\n第120段。<small>未完成")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while store.preview?.formatted?.paragraphs.last != "第120段。", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.preview?.formatted?.paragraphs == ["第一段。", "第120段。"])
        #expect(store.preview?.prose == "第一段。\n第120段。")
        #expect(store.actionText == "新故事")
        store.update(narration: "不应回填")
        store.reset()
        store.update(narration: "已关闭")
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.preview == nil && store.latestNarration.isEmpty)
        #expect(store.actionText.isEmpty && store.startedAt == nil)
    }

    @Test func transcriptBackSwipeKeepsIntentionalNavigationAndProtectsActiveTurns() {
        let swipe = CGSize(width: 284, height: 8)
        #expect(StorySessionTheaterView.acceptsTranscriptBackSwipe(startX: 24, translation: swipe, submitting: false))
        #expect(!StorySessionTheaterView.acceptsTranscriptBackSwipe(startX: 24, translation: swipe, submitting: true))
        #expect(!StorySessionTheaterView.acceptsTranscriptBackSwipe(startX: 120, translation: swipe, submitting: false))
        #expect(!StorySessionTheaterView.acceptsTranscriptBackSwipe(startX: 12,
            translation: CGSize(width: 98, height: -302), submitting: false))
        #expect(!StorySessionTheaterView.acceptsTranscriptBackSwipe(startX: 12,
            translation: CGSize(width: -110, height: 0), submitting: false))
    }

    @Test func openingPanelAndNativeFallbackShareOneRenderUntilTheirInputChanges() async throws {
        let session = UUID()
        let cache = StoryTurnRenderCache()
        let widget = "<div class='option-region'></div><script>window.choice=true</script>"
        let rule = StoryRegexRule(name: "面板", pattern: "<choices>.*?</choices>", replacement: widget,
                                  enabled: true, stages: [.display], placement: [2], maxDepth: 0)
        let pipeline = StoryRegexPipeline().addingPresetRules([rule])
        let text = "<think>思考</think>岸边<choices>1. 先听听</choices>"
        func input(_ narrative: String, using rules: StoryRegexPipeline, turns: [StoryTurn] = []) -> StoryTurnRenderCache.Input {
            .opening(sessionID: session, text: narrative, turns: turns, pipeline: rules, fingerprint: rules.cacheFingerprint)
        }
        let opening = input(text, using: pipeline)
        let displayed = cache.render(opening)
        #expect(displayed.renderedNarration == "岸边" + widget)
        #expect(displayed.smallBlock.choices.isEmpty)
        #expect(displayed.panels.count == 1 && displayed.panels[1]?.cleanedHTML == widget)
        let cached = try #require(cache.cached(input(text, using: pipeline)))
        #expect(cached.actionSource.choices == ["先听听"] && cached.thinkingSplit.thinking == "思考")
        #expect(cache.cached(input(text + "改", using: pipeline)) == nil)
        #expect(cache.cached(input(text, using: StoryRegexPipeline())) == nil)
        let reply = StoryTurn(id: UUID(), sequence: 1, action: "听", narration: "海浪")
        let historical = input(text, using: pipeline, turns: [reply])
        #expect(cache.cached(historical) == nil)
        await cache.prewarm(historical)
        let latest = try #require(cache.cached(historical))
        #expect(latest.smallBlock.choices == ["先听听"] && latest.panels.isEmpty)
        let onlyChoices = cache.render(input("<choices>1. 去海边</choices>", using: StoryRegexPipeline()))
        #expect(onlyChoices.segments.isEmpty && onlyChoices.actionSource.choices == ["去海边"])
        cache.clear()
        #expect(cache.cached(opening) == nil && cache.cached(historical) == nil)
    }

    @Test func prewarmedCardMatchesVisibleRenderAndInvalidatesOnEditOrClear() async throws {
        let cache = StoryTurnRenderCache(), id = UUID()
        let pipeline = try StoryRegexPipeline([.init(.display, pattern: "云朵", replacement: "白龙")])
        let prose = "一片云朵。\n```html\n<button>向前走</button>\n```"
        func input(_ text: String, using rules: StoryRegexPipeline) -> StoryTurnRenderCache.Input {
            .init(turnID: id, narration: text, depth: 0, messageDepth: 0, playerText: "走近",
                  playerDepth: 1, pipeline: rules, regexFingerprint: rules.cacheFingerprint)
        }

        let original = input(prose, using: pipeline)
        #expect(cache.cached(original) == nil)
        await cache.prewarm(original)
        let prepared = try #require(cache.cached(original))
        let visible = StoryTurnRenderCache().render(original)
        let panel = try #require(prepared.panels.values.first)
        #expect(prepared.panels.count == 1 && panel.isVisible && panel.cleanedHTML.contains("<button>"))
        let illustrated = StoryInlinePanelContent("<section>[img:mountain]云海</section>")
        #expect(illustrated.isVisible && illustrated.prompts == ["mountain"])
        #expect(illustrated.cleanedHTML == "<section>云海</section>")
        #expect(prepared.renderedNarration.contains("一片白龙。"))
        #expect(prepared.segments == visible.segments)
        #expect(prepared.displayedPlayerText == visible.displayedPlayerText)
        #expect(cache.cached(input("另一句", using: pipeline)) == nil)
        #expect(cache.cached(input(prose, using: StoryRegexPipeline())) == nil)

        cache.clear()
        #expect(cache.cached(original) == nil)
        let cancelled = Task { @MainActor in await cache.prewarm(original) }
        cancelled.cancel()
        await cancelled.value
        #expect(cache.cached(original) == nil)
        #expect(cache.render(original).segments == prepared.segments)
    }
}
