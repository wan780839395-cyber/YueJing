import XCTest
import UIKit

final class ReadingFlowUITests: XCTestCase {
    @MainActor private static var finalEvidenceCases: Set<String> = []
    @MainActor private static var pendingExitEvidenceCases: Set<String> = []
    @MainActor private static var hitProbeSessions: [String: String] = [:]
    @MainActor private static var hitProbeSequences: [String: Int] = [:]
    @MainActor private static var hitProbeRoutes: [String: String] = [:]
    @MainActor private static var hitProbeWindows: [String: String] = [:]
    @MainActor private static var hitProbePIDs: [String: Int] = [:]

    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDown() async throws {
        let testName = name
        await MainActor.run {
            let app = XCUIApplication()
            let key = ReadingFlowUITests.evidenceCase(testName)
            if !ReadingFlowUITests.finalEvidenceCases.contains(key) {
                ReadingFlowUITests.captureEvidence(app, testName: key, stage: "teardown-fallback",
                    includeExitReadiness: ReadingFlowUITests.pendingExitEvidenceCases.contains(key))
                ReadingFlowUITests.finalEvidenceCases.insert(key)
            }
            ReadingFlowUITests.pendingExitEvidenceCases.remove(key)
            app.terminate()
        }
        try await super.tearDown()
    }

    @MainActor func testSettingsCloseThenScrollExitAndReopenSameAndOtherBook() {
        withFixture { app in
            let shelfImport = app.scrollViews.buttons["导入书籍"].firstMatch
            XCTAssertTrue(shelfImport.waitForExistence(timeout: 10))
            open("UITest-Long-A", app)
            openSettings(app)
            app.buttons["reader.font.increase"].tap()
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("21"))
            let scroll = app.scrollViews["reader.settings.scroll"]
            let preview = scroll.descendants(matching: .any)["reader.typography.preview"].firstMatch
            XCTAssertTrue(preview.exists)
            let previewY = preview.frame.minY
            scroll.swipeUp(velocity: .slow)
            XCTAssertTrue(!preview.exists || preview.frame.minY < previewY - 1)
            closePanel(app)
            Self.captureEvidence(app, testName: name, stage: "probe-baseline", includeExitReadiness: true)
            let before = visibleCanvases(app)
            XCTAssertFalse(before.isEmpty)
            viewport(app).swipeUp(velocity: .slow)
            let after = visibleCanvases(app)
            XCTAssertFalse(after.isEmpty)
            XCTAssertNotEqual(after, before)
            Self.captureEvidence(app, testName: name, stage: "probe-after-scroll", includeExitReadiness: true)
            showTools(app); exitReader(app)
            open("UITest-Long-A", app); openSettings(app)
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("21"))
            closePanel(app); exitReader(app)
            open("UITest-Short-B", app)
            XCTAssertTrue(endMarker("UI-END-B", app).waitForExistence(timeout: 10))
        }
    }

    @MainActor func testReaderThemeDoesNotChangeShelfEnvironment() {
        withFixture { app in
            let probe = app.staticTexts["ui.fixture.shelf.scheme"]
            XCTAssertTrue(probe.waitForExistence(timeout: 15))
            guard let shelfScheme = probe.value as? String,
                  ["light", "dark"].contains(String(shelfScheme.split(separator: "|").first ?? "")) else {
                XCTFail("Mounted shelf did not expose a valid color scheme"); return
            }
            let choice = shelfScheme.hasPrefix("light") ? "dark" : "light"
            open("UITest-Long-A", app); openSettings(app)
            let swatch = app.buttons["reader.theme.\(choice)"]
            revealSetting(swatch, app); swatch.tap()
            XCTAssertTrue(swatch.isSelected)
            XCTAssertEqual(app.buttons["reader.theme.\(choice)"].value as? String, "已选择")
            closePanel(app); exitReader(app)
            XCTAssertTrue(probe.waitForExistence(timeout: 10))
            XCTAssertEqual(probe.value as? String, shelfScheme)
            open("UITest-Short-B", app); openSettings(app)
            revealSetting(swatch, app)
            XCTAssertTrue(swatch.isSelected)
            XCTAssertEqual(app.buttons["reader.theme.\(choice)"].value as? String, "已选择")
            closePanel(app)
        }
    }

    @MainActor func testV1MissingAppearanceDefaultsToInkAndManualMistSurvivesRelaunch() {
        withFixture(v1Fixture: "appearance") { app in
            let settings = app.buttons["library.tab.settings"]
            let ink = app.buttons["library.appearance.option.ink"]
            let mist = app.buttons["library.appearance.option.mist"]
            let menu = app.buttons["library.appAppearance"]
            let enterSettings = {
                let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "UITest-Short-B")).firstMatch
                XCTAssertTrue(book.waitForExistence(timeout: 10))
                self.waitHittable(settings); settings.tap()
                self.revealSetting(mist, app, in: app.scrollViews.firstMatch)
            }
            enterSettings()
            XCTAssertEqual(menu.value as? String, "墨夜")
            XCTAssertEqual(ink.value as? String, "已选择")
            XCTAssertEqual(mist.value as? String, "未选择")
            mist.tap()
            XCTAssertEqual(menu.value as? String, "柔雾")
            XCTAssertEqual(mist.value as? String, "已选择")

            app.terminate(); XCTAssertEqual(app.state, .notRunning)
            app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
            app.launch()
            enterSettings()
            XCTAssertEqual(menu.value as? String, "柔雾")
            XCTAssertEqual(ink.value as? String, "未选择")
            XCTAssertEqual(mist.value as? String, "已选择")
        }
    }

    @MainActor func testFrameReportTracksShelfAndClearsWithDeveloperMode() {
        withFixture(v1Fixture: "appearance") { app in
            let mode = openDeveloperSwitch(app)
            if mode.value as? String == "0" { mode.tap() }
            XCTAssertEqual(mode.value as? String, "1")
            let entry = app.buttons["library.importDiagnostics"]
            let toggle = app.buttons["diagnostics.frames.toggle"]
            let back = app.navigationBars["流畅度与导入诊断"].buttons.firstMatch
            let sample = app.descendants(matching: .any)["diagnostics.frames.书架"]
            @MainActor func openReport() {
                self.revealSetting(entry, app, in: app.scrollViews.firstMatch)
                entry.tap()
                self.waitHittable(toggle)
            }
            openReport()
            XCTAssertEqual(toggle.label, "开始记录")
            toggle.tap()
            XCTAssertEqual(toggle.label, "停止记录")
            waitHittable(back); back.tap()

            let shelf = app.buttons["library.tab.shelf"]
            waitHittable(shelf); shelf.tap()
            let search = app.textFields["library.shelf.search"]
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            app.scrollViews.firstMatch.swipeDown(velocity: .slow)
            _ = openDeveloperSwitch(app)
            openReport()
            XCTAssertTrue(sample.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.label, "停止记录")
            toggle.tap()
            XCTAssertEqual(toggle.label, "重新记录")
            XCTAssertTrue(sample.exists)
            waitHittable(back); back.tap()
            revealSetting(mode, app, in: app.scrollViews.firstMatch)
            mode.tap()
            XCTAssertFalse(entry.exists)
            mode.tap()
            openReport()
            XCTAssertEqual(toggle.label, "开始记录")
            XCTAssertFalse(sample.exists)
        }
    }

    @MainActor func testStoryColdLaunchFromExploreAndReentry() {
        // The default Debug fixture seeds books only. A clean Release simulator can use the same UI without any books.
        withFixture { app in
            let explore = app.buttons["library.tab.explore"]
            let portal = app.buttons["library.planned.entry.aiStory"]
            let empty = app.descendants(matching: .any)["story.sessions.empty"]
            let novel = app.buttons["story.action.new"]
            let tavern = app.buttons["story.action.tavern"]
            let importChat = app.buttons["story.action.importChat"]
            let checkEmptyLobby = {
                self.waitHittable(novel)
                XCTAssertTrue(empty.exists)
                XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "story.session.item.")).firstMatch.exists)
                let scroll = app.scrollViews.containing(.button, identifier: "story.action.new").firstMatch
                for action in [importChat, tavern] {
                    self.revealSetting(action, app, in: scroll)
                    XCTAssertTrue(action.isEnabled)
                }
                XCTAssertTrue(novel.isEnabled)
            }

            waitHittable(explore)
            explore.tap()
            revealSetting(portal, app, in: app.scrollViews.firstMatch)
            portal.tap()
            checkEmptyLobby()

            tavern.tap()
            let cancel = app.navigationBars["自由开局"].buttons["取消"]
            waitHittable(cancel)
            cancel.tap()
            waitHittable(novel)
            XCTAssertTrue(empty.exists)

            novel.tap()
            let returnToLobby = app.buttons["story.nav.back"]
            waitHittable(returnToLobby)
            XCTAssertTrue(app.descendants(matching: .any)["story.setup.wizard"].exists)
            XCTAssertTrue(app.buttons["story.setup.importBook"].exists)
            returnToLobby.tap()
            waitHittable(novel)
            XCTAssertTrue(empty.exists)

            let back = app.navigationBars["AI 故事"].buttons.matching(
                NSPredicate(format: "identifier != %@", "story.config.open")
            ).firstMatch
            waitHittable(back)
            back.tap()
            waitHittable(portal)
            XCTAssertFalse(empty.exists)
            portal.tap()
            checkEmptyLobby()
            XCTAssertEqual(app.state, .runningForeground)
        }
    }

    @MainActor private func openTurnHistory(_ app: XCUIApplication) -> XCUIElement {
        let shelf = app.scrollViews.firstMatch
        let explore = app.buttons["library.tab.explore"]
        waitHittable(explore)
        explore.tap()
        let hub = app.buttons["library.planned.entry.aiStory"]
        revealSetting(hub, app, in: shelf)
        hub.tap()
        let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "story.session.item.", "合成归舟人")).firstMatch
        revealSetting(story, app, in: shelf)
        story.tap()
        // A long transcript may have recycled the opening role heading.
        let scroll = app.scrollViews["story.turns.list"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        waitHittable(scroll.buttons["story.session.backToHub"])
        return scroll
    }

    @MainActor private func turnText(_ text: String, in scroll: XCUIElement) -> XCUIElement {
        scroll.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor private func requireGone(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, file: file, line: line)
    }

    @MainActor private func storyTailRemainsVisible(in scroll: XCUIElement, app: XCUIApplication,
                                                     file: StaticString = #filePath, line: UInt = #line) {
        let end = scroll.buttons["story.session.backToHub"]
        waitHittable(end, file: file, line: line)
        let jump = app.buttons["story.theater.jumpToBottom"].firstMatch
        requireGone(jump, file: file, line: line)
        // Sample across the live elapsed-time tick, without producing a token,
        // tapping a shortcut, or issuing another corrective swipe.
        let until = Date().addingTimeInterval(1.2)
        repeat {
            XCTAssertTrue(end.isHittable && !jump.exists, "手动到达末尾后发生回跳", file: file, line: line)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < until
    }

    @MainActor private func earlierAct(_ element: XCUIElement, in scroll: XCUIElement,
                                      file: StaticString = #filePath, line: UInt = #line) {
        // Earlier lazy rows can be absent from the accessibility tree. Move
        // towards earlier acts until mounted, then use their actual geometry.
        let deadline = Date().addingTimeInterval(22)
        while Date() < deadline {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.midY > scroll.frame.midY {
                scroll.swipeUp(velocity: .slow)
            } else {
                scroll.swipeDown(velocity: .slow)
            }
        }
        waitHittable(element, timeout: 1, file: file, line: line)
    }

    // Crossing from the first long reply into the second should keep advancing
    // without the jump shortcut. Returning to the menu must settle on one session.
    @MainActor func testStoryTwoLongActsReadForwardAndReopenFromStableHub() {
        withFixture(v1Fixture: "turnRecovery", readingPair: true) { app in
            let scroll = self.openTurnHistory(app)
            let first = self.turnText("前一幕的余响", in: scroll)
            let end = scroll.buttons["story.session.backToHub"]
            let second = self.turnText("第二幕的远帆", in: scroll)
            for _ in 0..<2 {
                self.earlierAct(first, in: scroll)
                XCTAssertFalse(end.isHittable)
                let deadline = Date().addingTimeInterval(32)
                while !end.isHittable && Date() < deadline {
                    let before = end.frame
                    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.055, dy: 0.72))
                    let finish = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.055, dy: 0.30))
                    start.press(forDuration: 0.05, thenDragTo: finish, withVelocity: .default, thenHoldForDuration: 0.15)
                    let after = end.frame
                    if !before.isEmpty && !after.isEmpty {
                        XCTAssertLessThanOrEqual(after.minY, before.minY + 1, "向下读时被拉回旧幕")
                    }
                }
                self.waitHittable(second)
                self.waitHittable(end)
                XCTAssertFalse(first.isHittable)
            }
            end.tap()
            let sessions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "story.session.item.", "合成归舟人"))
            let entry = sessions.firstMatch
            self.waitHittable(entry)
            self.requireGone(scroll)
            self.requireGone(app.descendants(matching: .any)["story.sessions.loading"].firstMatch)
            let id = entry.identifier
            XCTAssertEqual(sessions.count, 1)
            self.waitHittable(app.buttons[id])
            app.buttons[id].tap()
            self.waitHittable(second)
            self.waitHittable(end)
            XCTAssertFalse(first.isHittable)
        }
    }

    @MainActor func testStoryRegenerationFollowsManualTailDuringSilenceAndRespectsReading() {
        withFixture(v1Fixture: "turnRecovery") { app in
            let scroll = self.openTurnHistory(app)
            let old = self.turnText("旧幕7的灯仍然亮着", in: scroll)
            let again = scroll.buttons["story.turn.regenerate.7"]
            self.revealForTap(again, in: scroll)
            XCTAssertTrue(old.exists)
            XCTAssertEqual(again.label, "重新生成")
            let footer = scroll.buttons["story.session.backToHub"]
            if footer.exists {
                // Both controls can be mounted without both fitting on screen.
                // The list return action must never cover the last act.
                XCTAssertLessThanOrEqual(old.frame.maxY, footer.frame.minY)
                XCTAssertLessThanOrEqual(again.frame.maxY, footer.frame.minY)
            }
            again.tap()
            let more = app.buttons["ui.turn.more"]
            self.waitHittable(more)
            self.requireGone(old)
            self.waitHittable(self.turnText("正在等新回复", in: scroll))
            XCTAssertTrue(scroll.descendants(matching: .any)["story.turn.action.7"].label.contains("第7盏灯"))
            let end = scroll.buttons["story.session.backToHub"]
            let jump = app.buttons["story.theater.jumpToBottom"].firstMatch
            scroll.swipeDown(velocity: .slow)
            self.waitHittable(jump)
            XCTAssertFalse(end.isHittable)
            // The reported bug happens on the very first visit to the end,
            // even while the network is still silent. No jump button here.
            // A single fast return exceeds the preceding slow movement. Stopping
            // when the footer first peeks in can still leave a gap under it.
            scroll.swipeUp(velocity: .fast)
            self.storyTailRemainsVisible(in: scroll, app: app)
            more.tap()
            let first = self.turnText("新段1已抵达", in: scroll)
            self.waitHittable(first)
            self.storyTailRemainsVisible(in: scroll, app: app)

            scroll.swipeDown(velocity: .slow)
            self.waitHittable(jump)
            XCTAssertFalse(end.isHittable)
            more.tap()
            let second = self.turnText("新段2已抵达", in: scroll)
            XCTAssertTrue(second.waitForExistence(timeout: 10))
            XCTAssertFalse(end.isHittable)
            XCTAssertFalse(second.isHittable)
            self.waitHittable(jump)
            jump.tap()
            self.waitHittable(second)
            app.buttons["ui.turn.finish"].tap()
            self.requireGone(more)
            let final = self.turnText("归舟抵岸，灯火落定", in: scroll)
            self.waitHittable(final)
            self.storyTailRemainsVisible(in: scroll, app: app)
            XCTAssertFalse(scroll.buttons["story.turn.regenerate.8"].exists)

            let previous = scroll.buttons["story.turn.previousCandidate"]
            let next = scroll.buttons["story.turn.nextCandidate"]
            // A shorter answer followed by a longer one used to leave the whole
            // viewport empty at 100%. Neither a swipe nor a jump can repair it here.
            for _ in 0..<2 {
                self.waitHittable(previous)
                previous.tap()
                self.waitHittable(old)
                self.requireGone(final)
                self.waitHittable(end)
                XCTAssertLessThanOrEqual(old.frame.maxY, end.frame.minY)
                self.waitHittable(next)
                next.tap()
                self.waitHittable(final)
                self.requireGone(old)
                self.waitHittable(end)
                XCTAssertLessThanOrEqual(final.frame.maxY, end.frame.minY)
            }
            self.storyTailRemainsVisible(in: scroll, app: app)
        }
    }

    @MainActor func testStoryRegenerationRestoresCancellationAndFailureThenAcceptsOneBurst() {
        withFixture(v1Fixture: "turnRecovery") { app in
            let scroll = self.openTurnHistory(app)
            let old = self.turnText("旧幕7的灯仍然亮着", in: scroll)
            let again = scroll.buttons["story.turn.regenerate.7"]
            let more = app.buttons["ui.turn.more"]
            for finish in ["story.streaming.cancel", "ui.turn.fail", "ui.turn.finish"] {
                self.revealForTap(again, in: scroll)
                again.tap()
                self.waitHittable(more)
                self.requireGone(old)
                if finish == "story.streaming.cancel" {
                    more.tap()
                    self.waitHittable(self.turnText("新段1已抵达", in: scroll))
                }
                let button = app.buttons[finish]
                self.waitHittable(button)
                button.tap()
                self.requireGone(more)
                if finish == "ui.turn.finish" {
                    self.waitHittable(self.turnText("归舟抵岸，灯火落定", in: scroll))
                    XCTAssertTrue(scroll.buttons["story.turn.previousCandidate"].waitForExistence(timeout: 10))
                    XCTAssertFalse(old.exists)
                } else {
                    self.waitHittable(old)
                    XCTAssertFalse(self.turnText("新段1已抵达", in: scroll).exists)
                }
                self.storyTailRemainsVisible(in: scroll, app: app)
                if finish != "ui.turn.finish" {
                    XCTAssertFalse(scroll.buttons["story.turn.previousCandidate"].exists)
                }
            }
        }
    }

    // A re-preview launched from the progress sheet or the failure queue
    // should never be hidden behind a dismissing sheet or send on its own.
    @MainActor func testStoryFailureSheetsReopenOnePreviewBeforeSending() {
        withFixture(v1Fixture: "turnRecovery") { app in
            let scroll = self.openTurnHistory(app)
            let again = scroll.buttons["story.turn.regenerate.7"]
            self.revealForTap(again, in: scroll)
            again.tap()
            let interrupt = app.buttons["ui.turn.fail"]
            for viaQueue in [false, true] {
                self.waitHittable(interrupt)
                interrupt.tap()
                self.requireGone(interrupt)
                let old = self.turnText("旧幕7的灯仍然亮着", in: scroll)
                self.waitHittable(old)
                let details = app.buttons["story.theater.progressStrip"]
                self.waitHittable(details)
                details.tap()
                if viaQueue {
                    let queue = app.buttons["story.session.banner.queue"]
                    self.waitHittable(queue)
                    queue.tap()
                    let retry = app.buttons["story.requestLog.retry.chat"].firstMatch
                    self.waitHittable(retry)
                    retry.tap()
                } else {
                    let retry = app.buttons["story.session.banner.retry"]
                    self.waitHittable(retry)
                    retry.tap()
                }
                let send = app.buttons["story.genConfirm.send"]
                self.waitHittable(send)
                XCTAssertFalse(interrupt.exists)
                send.tap()
                self.requireGone(send)
            }
            let finish = app.buttons["ui.turn.finish"]
            self.waitHittable(finish)
            finish.tap()
            self.waitHittable(self.turnText("归舟抵岸，灯火落定", in: scroll))
            XCTAssertTrue(scroll.buttons["story.turn.previousCandidate"].waitForExistence(timeout: 10))
            XCTAssertFalse(scroll.buttons["story.turn.regenerate.8"].exists)
        }
    }

    @MainActor func testStoryDeletingOneActKeepsLaterActionsAndRenumbersThem() {
        withFixture(v1Fixture: "turnRecovery") { app in
            let scroll = self.openTurnHistory(app)
            let remove = scroll.buttons["story.turn.remove.5"]
            self.earlierAct(remove, in: scroll)
            remove.tap()
            let one = app.buttons["story.turn.review.deleteOnly"]
            let rest = app.buttons["story.turn.review.deleteThroughLatest"]
            self.waitHittable(one)
            XCTAssertTrue(one.label.contains("只删除第 5 幕"))
            XCTAssertTrue(rest.label.contains("删除第 5 至 7 幕"))
            app.buttons["story.turn.review.cancel"].tap()
            self.requireGone(one)
            self.earlierAct(remove, in: scroll)
            remove.tap()
            self.waitHittable(one)
            one.tap()
            self.requireGone(one)
            self.waitHittable(scroll.buttons["story.turn.regenerate.6"])
            XCTAssertFalse(scroll.buttons["story.turn.regenerate.7"].exists)
            let sixth = scroll.descendants(matching: .any)["story.turn.action.6"]
            self.earlierAct(sixth, in: scroll)
            XCTAssertTrue(sixth.label.contains("第7盏灯"))
            let fifth = scroll.descendants(matching: .any)["story.turn.action.5"]
            self.earlierAct(fifth, in: scroll)
            XCTAssertTrue(fifth.label.contains("第6盏灯"))
            XCTAssertFalse(app.buttons["ui.turn.more"].exists)
        }
    }

    @MainActor func testStoryContinueKeepsFifthAndDeletingThroughLatestReturnsToFourth() {
        withFixture(v1Fixture: "turnRecovery") { app in
            let scroll = self.openTurnHistory(app)
            let resume = scroll.buttons["story.turn.continueHere.5"]
            self.earlierAct(resume, in: scroll)
            resume.tap()
            let keep = app.buttons["story.turn.review.continueFromHere"]
            self.waitHittable(keep)
            XCTAssertFalse(app.buttons["story.turn.review.deleteOnly"].exists)
            keep.tap()
            self.requireGone(keep)
            self.waitHittable(scroll.buttons["story.turn.regenerate.5"])
            XCTAssertFalse(scroll.buttons["story.turn.regenerate.6"].exists)
            XCTAssertTrue(self.turnText("小舟驶过第5座桥", in: scroll).exists)
            let remove = scroll.buttons["story.turn.remove.5"]
            self.revealForTap(remove, in: scroll)
            remove.tap()
            let through = app.buttons["story.turn.review.deleteThroughLatest"]
            self.waitHittable(through)
            XCTAssertTrue(through.label.contains("删除第 5 幕"))
            through.tap()
            self.requireGone(through)
            self.waitHittable(scroll.buttons["story.turn.regenerate.4"])
            XCTAssertTrue(self.turnText("小舟驶过第4座桥", in: scroll).exists)
            XCTAssertFalse(scroll.buttons["story.turn.regenerate.5"].exists)
            XCTAssertFalse(app.buttons["ui.turn.more"].exists)
        }
    }

    @MainActor func testStoryCachedIllustrationOpensFromProseAndGallery() {
        withFixture(v1Fixture: "imagePreview") { app in
            let scroll = app.scrollViews.firstMatch
            let explore = app.buttons["library.tab.explore"]
            self.waitHittable(explore); explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            self.revealSetting(hub, app, in: scroll); hub.tap()
            let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "story.session.item.", "合成画师")).firstMatch
            self.revealSetting(story, app, in: scroll); story.tap()
            let theater = app.descendants(matching: .any)["story.screen"]
            XCTAssertTrue(theater.waitForExistence(timeout: 10))
            let proseScroll = theater.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            let proseOpen = proseScroll.buttons["story.illustration.open"]
            let close = app.buttons["story.illustration.close"]
            // The opening is the first item in this empty transcript. Wait for
            // its cached image before swiping; absence isn't a scroll direction.
            XCTAssertTrue(proseOpen.waitForExistence(timeout: 10), "Missing cached illustration: \(theater.debugDescription)")
            self.revealSetting(proseOpen, app, in: proseScroll)
            let card = proseScroll.descendants(matching: .any)["story.inlineImage.card"].firstMatch
            XCTAssertTrue(card.exists)
            let photo = proseOpen.frame, container = card.frame
            // The 2:3 synthetic portrait should occupy the card's inner width.
            // Allow adaptive margins, but catch a short, left-aligned thumbnail.
            XCTAssertGreaterThan(photo.width, container.width * 0.8)
            XCTAssertEqual(photo.midX, container.midX, accuracy: 3)
            XCTAssertEqual(photo.height, photo.width * 1.5, accuracy: 3)
            proseOpen.tap(); self.waitHittable(close); close.tap()
            let settings = app.buttons["story.session.settings"]
            self.waitHittable(settings); settings.tap()
            let entry = app.buttons["story.settings.imageGallery"]
            // The gallery row is created as the settings list scrolls into view.
            let settingsScroll = app.scrollViews["story.settings.scroll"]
            XCTAssertTrue(settingsScroll.waitForExistence(timeout: 10))
            self.revealSetting(entry, app, in: settingsScroll)
            XCTAssertTrue(entry.exists)
            XCTAssertTrue(entry.label.contains("生图画廊")); entry.tap()
            let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "story.imageGallery.item."))
            self.waitHittable(items.firstMatch); XCTAssertEqual(items.count, 1); items.firstMatch.tap()
            let detailOpen = app.buttons["story.imageGallery.detail.open"]
            self.waitHittable(detailOpen); detailOpen.tap(); self.waitHittable(close); close.tap()
            let back = app.navigationBars["插画详情"].buttons["关闭"]
            self.waitHittable(back); back.tap(); self.waitHittable(items.firstMatch); XCTAssertEqual(items.count, 1)
        }
    }

    @MainActor func testStoryDirectCinemaEvidenceAndCorrectionStayWithTheSelectedShot() {
        withFixture(v1Fixture: "imageEvidence") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
            let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                         "story.session.item.", "合成场记")).firstMatch
            revealSetting(story, app, in: app.scrollViews.firstMatch); story.tap()
            let theater = app.descendants(matching: .any)["story.screen"]
            XCTAssertTrue(theater.waitForExistence(timeout: 10))
            let scroll = theater.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            let evidence = scroll.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "本镜依据")).firstMatch
            revealForTap(evidence, in: scroll); evidence.tap()
            let quote = scroll.staticTexts["story.cinema.sourceExcerpt"]
            XCTAssertTrue(quote.waitForExistence(timeout: 10))
            XCTAssertTrue(quote.label.contains("旅人穿着青衫") && quote.label.contains("且慢"))
            XCTAssertTrue(scroll.staticTexts["本图生成提示词"].exists)
            let correction = app.buttons["story.cinema.correctShot"]
            revealForTap(correction, in: scroll)
            correction.tap()
            let confirm = app.buttons["story.cinema.retake.confirm"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 10))
            XCTAssertFalse(confirm.isEnabled, "A correction needs instructions before it can be submitted")
            let cancel = app.navigationBars["导演，请再拍一条"].buttons["取消"]
            waitHittable(cancel); cancel.tap()
            revealForTap(correction, in: scroll)
            let photo = scroll.buttons["story.illustration.open"]
            revealForTap(photo, in: scroll); photo.tap()
            let close = app.buttons["story.illustration.close"]
            waitHittable(close); close.tap()
            XCTAssertTrue(theater.exists)
        }
    }

    @MainActor func testStoryWorldLocalPlanBecomesNewsWithoutInventingAScene() {
        withFixture(v1Fixture: "seedStoryPair") { app in
            let panel = app.descendants(matching: .any)["story.world.panel"]
            let add = app.buttons["story.world.schedule"]
            let recorded = app.descendants(matching: .any)["story.world.recorded"]
            let event = "731908"
            XCTContext.runActivity(named: "从合成开局进入世界与场记") { _ in
                let explore = app.buttons["library.tab.explore"]
                waitHittable(explore); explore.tap()
                let hub = app.buttons["library.planned.entry.aiStory"]
                revealForTap(hub, in: app.scrollViews.firstMatch); hub.tap()
                let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                    "story.session.item.", "合成甲")).firstMatch
                XCTAssertTrue(story.waitForExistence(timeout: 10))
                revealForTap(story, in: app.scrollViews.firstMatch); story.tap()
                let settings = app.buttons["story.session.settings"]
                waitHittable(settings); settings.tap()
                let world = app.buttons["story.settings.world"]
                revealForTap(world, in: app.scrollViews["story.settings.scroll"]); world.tap()
                XCTAssertTrue(panel.waitForExistence(timeout: 10))
                let snapshot = app.staticTexts["story.world.time"]
                XCTAssertTrue(snapshot.waitForExistence(timeout: 10))
                XCTAssertFalse(snapshot.label.isEmpty)
                XCTAssertFalse(recorded.exists)
            }
            let confirm = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "story.world.confirm.")).element
            XCTContext.runActivity(named: "本地登记约定，等玩家确认发生") { _ in
                revealForTap(add, in: panel); add.tap()
                // A firstMatch walk queried individual attributes across every
                // sheet behind the editor. Resolve the unique field in a snapshot.
                let field = app.textFields["story.world.plan.title"]
                waitHittable(field); field.tap(); field.typeText(event)
                let save = app.buttons["story.world.plan.save"]
                waitHittable(save)
                XCTAssertTrue(save.isEnabled)
                save.tap()
                XCTAssertTrue(panel.waitForExistence(timeout: 10))
                revealForTap(confirm, in: panel)
                XCTAssertTrue(app.staticTexts[event].exists)
                XCTAssertFalse(recorded.exists)
                confirm.tap()
                let resolved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    panel.exists && !confirm.exists && !app.staticTexts[event].exists
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [resolved], timeout: 10), .completed)
            }
            XCTContext.runActivity(named: "见闻收录玩家确认的事实，尚未产生正文场记") { _ in
                let news = app.buttons["story.world.news"]
                revealForTap(news, in: panel)
                XCTAssertFalse(recorded.exists)
                news.tap()
                let report = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                    "story.world.event.", event)).element
                XCTAssertTrue(report.waitForExistence(timeout: 10))
            }
        }
    }

    @MainActor private func openHandFixtureStory(_ app: XCUIApplication) {
        let explore = app.buttons["library.tab.explore"]
        waitHittable(explore); explore.tap()
        let hub = app.buttons["library.planned.entry.aiStory"]
        revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
        let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "story.session.item.", "合成旅人")).firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        revealSetting(story, app, in: app.scrollViews.firstMatch); story.tap()
    }

    @MainActor private func openPresetDetail(_ app: XCUIApplication) -> XCUIElement {
        let explore = app.buttons["library.tab.explore"]
        waitHittable(explore)
        explore.tap()
        let hub = app.buttons["library.planned.entry.aiStory"]
        revealSetting(hub, app, in: app.scrollViews.firstMatch)
        hub.tap()
        let config = app.buttons["story.config.open"]
        waitHittable(config)
        config.tap()
        let presets = app.buttons["story.config.presets"]
        revealForTap(presets, in: app.scrollViews.firstMatch)
        presets.tap()
        let inspect = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "story.preset.inspect.")).firstMatch
        revealForTap(inspect, in: app.scrollViews.firstMatch)
        inspect.tap()
        return app.scrollViews["story.preset.detail"].firstMatch
    }

    @MainActor private func checkPresetRegexStatus(_ title: String, in app: XCUIApplication,
                                                   file: StaticString = #filePath, line: UInt = #line) {
        let label = app.descendants(matching: .any)["story.preset.regex.status"].firstMatch
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == 1 AND label == %@", title), object: label)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed, file: file, line: line)
    }

    // Merely viewing an existing undecided preset changes nothing. The visible
    // default applies on selection, and cannot override a later revocation.
    @MainActor func testStoryFirstPresetSelectionShowsTheDefaultAndKeepsRevocation() {
        withFixture(v1Fixture: "presetConsent") { app in
            var scroll = self.openPresetDetail(app)
            let initial = app.switches["story.preset.regex.initial"].firstMatch
            let pick = app.buttons["story.preset.detail.pick"].firstMatch
            self.revealForTap(initial, in: scroll)
            XCTAssertEqual(initial.value as? String, "1")
            self.checkPresetRegexStatus("预设正则待授权", in: app)
            self.revealForTap(pick, in: scroll)
            XCTAssertEqual(pick.label, "设为全局预设")
            pick.tap()
            self.checkPresetRegexStatus("已允许本预设正则", in: app)
            app.terminate()
            app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
            app.launch()
            scroll = self.openPresetDetail(app)
            self.checkPresetRegexStatus("已允许本预设正则", in: app)
            XCTAssertFalse(initial.exists)
            let revoke = app.buttons["story.preset.regex.deny"].firstMatch
            self.revealForTap(revoke, in: scroll)
            revoke.tap()
            self.checkPresetRegexStatus("未允许本预设正则", in: app)
            for (before, after) in [("取消全局预设", "设为全局预设"), ("设为全局预设", "取消全局预设")] {
                self.revealForTap(pick, in: scroll)
                XCTAssertEqual(pick.label, before)
                pick.tap()
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", after), object: pick)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed)
                self.checkPresetRegexStatus("未允许本预设正则", in: app)
                XCTAssertFalse(initial.exists)
            }
        }
    }

    // A legacy pending choice remains editable. Each decision survives closing
    // the app, and a previous refusal never prevents a user from granting later.
    @MainActor func testStoryPresetRegexRefusalGrantAndRevocationSurviveRelaunch() {
        withFixture(v1Fixture: "presetConsent") { app in
            var scroll = self.openPresetDetail(app)
            self.checkPresetRegexStatus("预设正则待授权", in: app)
            for (action, label, expected) in [
                ("deny", "不允许", "未允许本预设正则"),
                ("allow", "允许使用", "已允许本预设正则"),
                ("deny", "撤销授权", "未允许本预设正则")
            ] {
                let button = app.buttons["story.preset.regex." + action].firstMatch
                self.revealForTap(button, in: scroll)
                XCTAssertEqual(button.label, label)
                button.tap()
                self.checkPresetRegexStatus(expected, in: app)
                app.terminate()
                app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
                app.launch()
                scroll = self.openPresetDetail(app)
                self.checkPresetRegexStatus(expected, in: app)
            }
        }
    }

    // A switch and then a sheet edit must leave this same middle row in
    // reach without any corrective scroll. Check the saved results on reopen.
    @MainActor func testStoryPresetTimelineKeepsEditedEntryVisibleAndPersistsBothChanges() {
        withFixture(v1Fixture: "presetTimeline") { app in
            @MainActor func openMiddle() -> XCUIElement {
                let scroll = self.openPresetDetail(app)
                let target = app.switches["story.preset.entry.toggle.14"].firstMatch
                let edit = app.buttons["story.preset.entry.edit.14"]
                // Flick to the middle, then use the card gutter so a drag
                // cannot press a disclosure. Never scroll after the edit.
                let deadline = Date().addingTimeInterval(30)
                XCTAssertTrue(scroll.waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow)))
                let viewport = scroll.frame
                while true {
                    if target.exists {
                        let frame = target.frame
                        let delta = frame.midY - (viewport.minY + viewport.height * 0.4)
                        if viewport.contains(frame), edit.exists, viewport.contains(edit.frame) {
                            XCTAssertTrue(target.isHittable, "预设条目开关未就绪")
                            XCTAssertTrue(edit.isHittable, "同一条目的编辑入口未就绪")
                            break
                        }
                        guard Date() < deadline else {
                            XCTFail("预设条目已加载，仍无法同时操作开关与编辑按钮")
                            break
                        }
                        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.055, dy: delta > 0 ? 0.85 : 0.25))
                        let travel = min(abs(delta), viewport.height * 0.6)
                        let end = start.withOffset(CGVector(dx: 0, dy: delta > 0 ? -travel : travel))
                        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
                    } else if Date() < deadline {
                        scroll.swipeUp(velocity: .fast)
                    } else {
                        XCTFail("未滚动到预设中段")
                        break
                    }
                }
                return target
            }
            let toggle = openMiddle()
            let start = toggle.frame.midY
            @MainActor func checkSavedSwitch(renamed: Bool, line: UInt = #line) {
                // This row was already on screen. isHittable also requires existence.
                // Resolving it twice in one poll can exhaust the waiter on a long list.
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    toggle.isHittable
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                               "保存后原位置的条目开关应可直接点击", line: line)
                do {
                    // Read position, name and switch state from the same accessibility tree.
                    let row = try toggle.snapshot()
                    XCTAssertEqual(row.identifier, "story.preset.entry.toggle.14", line: line)
                    XCTAssertEqual(row.frame.midY, start, accuracy: 2, line: line)
                    XCTAssertTrue(row.isEnabled, line: line)
                    XCTAssertEqual(row.value as? String, "0", line: line)
                    if renamed { XCTAssertTrue(row.label.contains("R"), line: line) }
                } catch {
                    XCTFail("保存后无法读取原位置的条目开关：\(error)", line: line)
                }
            }
            XCTAssertEqual(toggle.value as? String, "1")
            let control = toggle.switches.firstMatch
            self.waitHittable(control)
            control.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0' AND enabled == 1"), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed)
            checkSavedSwitch(renamed: false)
            let edit = app.buttons["story.preset.entry.edit.14"]
            self.waitHittable(edit)
            edit.tap()
            let name = app.textFields["story.preset.entryEditor.name"]
            self.waitHittable(name)
            name.tap()
            name.typeText("R")
            let savedName = name.value as? String
            XCTAssertTrue(savedName?.contains("R") == true)
            let save = app.buttons["story.preset.entryEditor.save"]
            self.waitHittable(save)
            save.tap()
            self.requireGone(name)
            checkSavedSwitch(renamed: true)
            app.terminate()
            app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
            app.launch()
            let restored = openMiddle()
            XCTAssertEqual(restored.value as? String, "0")
            XCTAssertTrue(restored.label.contains("R"))
            let reopened = restored.switches.firstMatch
            self.waitHittable(reopened)
            reopened.tap()
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1' AND enabled == 1"), object: restored)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
            self.waitHittable(restored)
        }
    }

    @MainActor private func openPluginSettingsFixture(_ app: XCUIApplication) {
        openHandFixtureStory(app)
        let settings = app.buttons["story.session.settings"]
        waitHittable(settings)
        // This fixture opens plain prose. Its offscreen extension runtime
        // should never come before the settings button in the reading order.
        XCTAssertFalse(app.webViews.firstMatch.exists, "后台网页不应出现在纯文字剧场的读屏树中")
        settings.tap()
        let workshop = app.buttons["story.settings.extensionsWorkshop"]
        // On small screens the workshop is more than one gesture below the
        // fold. Follow the settings scroll until the actual button is hittable.
        let scroll = app.scrollViews["story.settings.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        revealSetting(workshop, app, in: scroll)
        workshop.tap()
        let plugins = app.buttons["story.settings.pluginOptions"]
        waitHittable(plugins)
        plugins.tap()
        let edit = app.buttons["story.plugin.options.yj-settings-wren"]
        revealForTap(edit, in: app.scrollViews["story.tavern.plugins.list"], timeout: 20)
        edit.tap()
        XCTAssertTrue(app.scrollViews["story.plugin.options.form"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.webViews.firstMatch.exists, "原生设置不应同时读出下方的网页控件")
    }

    // The author button is on the live document, not a native command. Closing
    // and reopening through the shared tools menu must neither reset nor replay it.
    @MainActor func testStoryOrbOpensAuthorMenuWithoutPressingItsButton() {
        withFixture(v1Fixture: "pluginSettings") { app in
            openHandFixtureStory(app)
            let orb = app.buttons["story.floatingOrb.button"]
            let drawer = app.scrollViews["story.floatingOrb.menu"]
            let done = app.buttons["story.plugin.panel.done"]
            let web = app.webViews.firstMatch
            for (index, suffix) in ["plugin.yj-settings-wren", "tools"].enumerated() {
                waitHittable(orb)
                orb.tap()
                let item = app.buttons["story.floatingOrb." + suffix]
                revealForTap(item, in: drawer)
                item.tap()
                let button = web.buttons["鸣钟 \(index) 次"]
                waitHittable(button, timeout: 25)
                if index == 0 {
                    button.tap()
                    waitHittable(web.buttons["鸣钟 1 次"])
                    let native = app.segmentedControls["story.plugin.options.mode"].buttons["阅境设置"]
                    waitHittable(native)
                    native.tap()
                    XCTAssertTrue(app.scrollViews["story.plugin.options.form"].waitForExistence(timeout: 10))
                    XCTAssertFalse(web.exists)
                }
                waitHittable(done)
                done.tap()
                waitHittable(orb)
                XCTAssertFalse(web.exists)
            }
        }
    }

    // A real extension vetoes the first edit and rejects the next Promise.
    // Rereading must preserve the input and only a third tap can save it.
    @MainActor func testStoryPluginDraftSurvivesVetoAndAsyncFailureUntilExplicitRetry() {
        withFixture(v1Fixture: "pluginSettings") { app in
            openPluginSettingsFixture(app)
            let form = app.scrollViews["story.plugin.options.form"]
            let input = app.textFields.matching(NSPredicate(format: "label == %@", "沿岸留言")).firstMatch
            let apply = app.buttons["应用"]
            let restore = app.buttons["还原"]
            let refused = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "插件未确认这次修改")).firstMatch
            let readback = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已从页面读回新值")).firstMatch
            let draft = "ferry"
            revealForTap(input, in: form, timeout: 20)
            input.tap()
            input.typeText(draft)
            let keyboard = app.buttons["story.keyboard.dismiss"]
            if keyboard.exists && keyboard.isHittable { keyboard.tap() }
            for attempt in 1...3 {
                revealForTap(apply, in: form)
                XCTAssertTrue(apply.isEnabled)
                XCTAssertEqual(input.value as? String, draft)
                apply.tap()
                let count = app.staticTexts["留言提交 \(attempt) 次"]
                XCTAssertTrue(count.waitForExistence(timeout: 10))
                if attempt < 3 {
                    XCTAssertTrue(refused.waitForExistence(timeout: 10))
                    XCTAssertFalse(readback.exists)
                    XCTAssertEqual(input.value as? String, draft)
                    XCTAssertTrue(restore.exists && apply.isEnabled)
                    if attempt == 1 {
                        let refresh = app.buttons["重新读取插件设置"]
                        revealForTap(refresh, in: form)
                        refresh.tap()
                    } else {
                        // Force a new SwiftUI field and a fresh read of the same live document.
                        let panel = app.buttons["在原版面板查看所有选项"]
                        revealForTap(panel, in: form)
                        panel.tap()
                        let back = app.segmentedControls["story.plugin.options.mode"].buttons["阅境设置"]
                        waitHittable(back)
                        requireGone(input)
                        XCTAssertTrue(app.webViews.buttons["近岸"].firstMatch.waitForExistence(timeout: 10))
                        back.tap()
                        requireGone(app.webViews.firstMatch)
                    }
                    revealForTap(input, in: form, timeout: 20)
                    XCTAssertTrue(count.exists)
                    XCTAssertEqual(input.value as? String, draft)
                }
            }
            XCTAssertTrue(readback.waitForExistence(timeout: 10))
            XCTAssertEqual(input.value as? String, draft)
            XCTAssertFalse(apply.exists || restore.exists)
            let done = app.buttons["story.plugin.panel.done"]
            waitHittable(done)
            done.tap()
            waitHittable(app.buttons["story.plugin.options.yj-settings-wren"])
            app.terminate()
            XCTAssertEqual(app.state, .notRunning)
            app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
            app.launch()
            openPluginSettingsFixture(app)
            revealForTap(input, in: form, timeout: 20)
            XCTAssertEqual(input.value as? String, draft)
            XCTAssertFalse(apply.exists || restore.exists || readback.exists)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "留言提交 ")).firstMatch.exists)
            waitHittable(done)
            done.tap()
            waitHittable(app.buttons["story.plugin.options.yj-settings-wren"])
        }
    }

    // A player can configure an inactive page, return to the first one and
    // relaunch. The original page stays untouched throughout native navigation.
    @MainActor func testStoryPluginSettingsNavigateMountedTabsAndSaveAcrossRelaunch() {
        withFixture(v1Fixture: "pluginSettings") { app in
            let form = app.scrollViews["story.plugin.options.form"]
            let near = form.buttons["近岸"]
            let far = form.buttons["小岛"]
            let sail = form.switches.matching(NSPredicate(format: "label == %@", "显示远帆")).firstMatch
            let lamp = form.switches.matching(NSPredicate(format: "label == %@", "显示岸灯")).firstMatch
            let done = app.buttons["story.plugin.panel.done"]
            @MainActor func expectSail(_ value: String) {
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ AND enabled == 1", value), object: sail)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 15), .completed)
                XCTAssertFalse(lamp.exists)
            }
            for pass in 0...1 {
                openPluginSettingsFixture(app)
                waitHittable(near)
                XCTAssertTrue(near.isSelected)
                XCTAssertEqual(lamp.value as? String, "0")
                XCTAssertFalse(sail.exists)
                waitHittable(far)
                far.tap()
                expectSail(pass == 0 ? "0" : "1")
                if pass == 0 {
                    let toggle = sail.switches.firstMatch
                    waitHittable(toggle)
                    toggle.tap()
                    expectSail("1")
                    near.tap()
                    waitHittable(lamp)
                    XCTAssertEqual(lamp.value as? String, "0")
                    XCTAssertFalse(sail.exists)
                    far.tap()
                    expectSail("1")
                }
                waitHittable(done)
                done.tap()
                waitHittable(app.buttons["story.plugin.options.yj-settings-wren"])
                if pass == 0 {
                    app.terminate()
                    XCTAssertEqual(app.state, .notRunning)
                    app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
                    app.launch()
                }
            }
        }
    }

    @MainActor func testStoryPluginSettingsSaveOnlyTheFieldPersistedByThePluginAcrossRelaunch() {
        withFixture(v1Fixture: "pluginSettings") { app in
            let form = app.scrollViews["story.plugin.options.form"]
            @MainActor func expectSwitch(_ name: String, _ value: String) -> XCUIElement {
                // The original document also has a switch with the same label.
                // Inspect the native row and operate its actual switch, not the label.
                let control = form.switches.matching(NSPredicate(format: "label == %@", name)).firstMatch
                let toggle = control.switches.firstMatch
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    control.exists && control.isHittable && control.isEnabled && control.value as? String == value
                        && toggle.exists && toggle.isHittable && toggle.isEnabled
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, name)
                return toggle
            }
            openPluginSettingsFixture(app)
            expectSwitch("本页波纹", "0").tap()
            _ = expectSwitch("本页波纹", "1")
            let readback = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已从页面读回新值")).firstMatch
            XCTAssertTrue(readback.waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已写入本机")).firstMatch.exists)
            expectSwitch("显示岸灯", "0").tap()
            _ = expectSwitch("显示岸灯", "1")
            let done = app.buttons["story.plugin.panel.done"]
            waitHittable(done)
            done.tap()
            waitHittable(app.buttons["story.plugin.options.yj-settings-wren"])
            app.terminate()
            XCTAssertEqual(app.state, .notRunning)
            app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
            app.launch()
            openPluginSettingsFixture(app)
            _ = expectSwitch("显示岸灯", "1")
            _ = expectSwitch("本页波纹", "0")
            XCTAssertFalse(readback.exists)
            waitHittable(done)
            done.tap()
            waitHittable(app.buttons["story.plugin.options.yj-settings-wren"])
        }
    }

    @MainActor func testStorySettingsDirectoryPinsALegacyPersonToTheHand() {
        withFixture(v1Fixture: "legacyHand") { app in
            openHandFixtureStory(app)
            let settings = app.buttons["story.session.settings"]
            let scroll = app.scrollViews["story.settings.scroll"]
            let hand = app.buttons["story.settings.hand"]
            let common = app.buttons["story.handDeck.scope.common"]
            let all = app.buttons["story.handDeck.scope.collection"]
            waitHittable(settings); settings.tap()
            revealForTap(hand, in: scroll); hand.tap()
            waitHittable(common)
            XCTAssertEqual(common.label, "常用，1 张")
            XCTAssertEqual(all.label, "全部手牌，3 张")
            common.tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                common.exists && common.isSelected
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed)
            let close = app.buttons["story.handDeck.close"]
            waitHittable(close); close.tap()
            waitHittable(settings); settings.tap()
            let directory = app.buttons["story.settings.people"]
            revealForTap(directory, in: scroll); directory.tap()
            let friend = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "story.people.person.", "桥边旧识"
            )).firstMatch
            waitHittable(friend); friend.tap()
            let pin = app.buttons["story.people.pin"]
            revealForTap(pin, in: app.collectionViews.firstMatch)
            XCTAssertTrue(pin.label.contains("置顶到常用"))
            pin.tap()
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                pin.exists && pin.label.contains("取消置顶")
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed)
            XCTAssertEqual(app.state, .runningForeground, "置顶的后台保存不应使剧场退出")
            let back = app.navigationBars["桥边旧识"].buttons.matching(
                NSPredicate(format: "identifier != %@ AND identifier != %@", "story.people.edit", "story.people.done")
            ).element
            waitHittable(back); back.tap()
            let handShelf = app.buttons["story.people.shelf.hand"]
            waitHittable(handShelf); handShelf.tap()
            let count = app.staticTexts["story.people.count"]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                count.exists && count.label == "2 人" && friend.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
            let done = app.buttons["story.people.done"]
            waitHittable(done); done.tap()
            waitHittable(settings); settings.tap()
            revealForTap(hand, in: scroll); hand.tap()
            waitHittable(common)
            XCTAssertTrue(common.isSelected)
            XCTAssertEqual(common.label, "常用，2 张")
            XCTAssertEqual(all.label, "全部手牌，3 张")
            let draw = app.buttons["story.handDeck.drawFocused"]
            waitHittable(draw); draw.tap()
            let next = app.buttons["story.handDeck.next"]
            waitHittable(next); next.tap()
            waitHittable(app.buttons["story.handDeck.person"])
            let flip = app.buttons["story.handDeck.flipDrawn"]
            waitHittable(flip); flip.tap()
            let profile = app.descendants(matching: .any)["story.handDeck.back"]
            waitHittable(profile)
            XCTAssertTrue(profile.label.contains("桥边旧识"))
        }
    }

    @MainActor func testStoryNewOpeningExplainsMissingDirectorAndLinksToItsProfile() {
        withFixture(v1Fixture: "openingDirector") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let portal = app.buttons["library.planned.entry.aiStory"]
            revealSetting(portal, app, in: app.scrollViews.firstMatch); portal.tap()
            let launch = app.buttons["story.action.tavern"]
            revealSetting(launch, app, in: app.scrollViews.firstMatch); launch.tap()
            let form = app.collectionViews.firstMatch
            let pure = form.switches["story.cast.pure"].firstMatch
            revealForTap(pure, in: form)
            if (pure.value as? String) == "1" {
                let toggle = pure.switches.firstMatch
                waitHittable(toggle)
                XCTAssertTrue(toggle.isEnabled)
                toggle.tap()
            }
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: pure)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
            let picker = app.descendants(matching: .any)["story.config.card.greetingPicker"].firstMatch
            revealForTap(picker, in: form); picker.tap()
            let custom = app.buttons["自定义开场"].firstMatch
            waitHittable(custom); custom.tap()
            let field = app.descendants(matching: .any)["story.tavern.customGreeting"].firstMatch
            revealForTap(field, in: form); field.tap()
            field.typeText("The last ferry arrives in cold rain.")
            let start = app.navigationBars["自由开局"].buttons["开始"]
            waitHittable(start); start.tap()

            let configure = app.buttons["story.opening.director.configure"]
            let dismiss = app.buttons["story.opening.director.dismiss"]
            waitHittable(configure)
            XCTAssertEqual(app.buttons.matching(identifier: "story.opening.director.configure").count, 1)
            XCTAssertFalse(app.buttons["story.opening.director.redo"].exists)
            configure.tap()
            XCTAssertTrue(app.staticTexts["story.model.directorDestination"].waitForExistence(timeout: 10))
            let close = app.buttons["story.model.close"]
            waitHittable(close); close.tap()
            waitHittable(dismiss)
            XCTAssertFalse(app.buttons["story.opening.director.redo"].exists)
            dismiss.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: configure)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
            waitHittable(app.buttons["story.session.settings"])
            XCTAssertFalse(dismiss.exists)
        }
    }

    @MainActor func testStoryCinemaArtAndTasteCanBeExploredWithoutSaving() {
        withFixture(v1Fixture: "legacyHand") { app in
            openHandFixtureStory(app)
            let settings = app.buttons["story.session.settings"]
            waitHittable(settings); settings.tap()
            let cinema = app.buttons["story.settings.cinema"]
            revealForTap(cinema, in: app.scrollViews["story.settings.scroll"]); cinema.tap()
            let list = app.collectionViews.firstMatch
            let art = app.buttons["story.cinema.artDesign"]
            revealForTap(art, in: list); art.tap()
            let paint = app.descendants(matching: .any)["story.cinema.art.character"].firstMatch
            XCTAssertTrue(paint.waitForExistence(timeout: 10))
            let motif = app.buttons["story.cinema.addMotif"]
            revealForTap(motif, in: list)
            let back = app.navigationBars["美术设计"].buttons.firstMatch
            waitHittable(back); back.tap()

            let taste = app.buttons["story.cinema.taste"]
            revealForTap(taste, in: list); taste.tap()
            let edits = app.buttons.matching(identifier: "story.cinema.editTaste")
            let add = app.buttons["story.cinema.addTaste"]
            revealForTap(add, in: list)
            let original = edits.count
            add.tap()
            let draft = app.descendants(matching: .any)["story.cinema.tasteText"].firstMatch
            waitHittable(draft); draft.tap(); draft.typeText("through a rain-streaked window")
            XCTAssertTrue(app.buttons["story.cinema.saveTaste"].isEnabled)
            let cancel = app.buttons["story.cinema.cancelTaste"]
            waitHittable(cancel); cancel.tap()
            waitHittable(add)
            XCTAssertEqual(edits.count, original)
            let exit = app.navigationBars["我的审美偏好"].buttons.firstMatch
            waitHittable(exit); exit.tap()
            let done = app.buttons["story.cinema.done"]
            waitHittable(done); done.tap()
            // Cinema is nested inside story settings. Leave both sheets in order.
            let closeSettings = app.navigationBars["故事设置"].buttons["story.settings.done"]
            waitHittable(closeSettings); closeSettings.tap()
            waitHittable(settings)
        }
    }

    @MainActor func testStorySettingsDirectorTasksAndPortraitsAreReachable() {
        withFixture(v1Fixture: "legacyHand") { app in
            openHandFixtureStory(app)
            let settings = app.buttons["story.session.settings"]
            let scroll = app.scrollViews["story.settings.scroll"]
            waitHittable(settings); settings.tap()
            let cinema = app.buttons["story.settings.cinema"]
            revealForTap(cinema, in: scroll); cinema.tap()
            let choices = app.collectionViews.firstMatch
            for option in ["fragment", "throughMoment", "scene"] {
                let button = app.buttons["story.cinema.scope.\(option)"]
                revealForTap(button, in: choices)
                if !button.isSelected { button.tap() }
                let picked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == YES"), object: button)
                XCTAssertEqual(XCTWaiter.wait(for: [picked], timeout: 5), .completed)
            }
            let module = app.buttons["story.cinema.module.storyboard"]
            revealForTap(module, in: app.collectionViews.firstMatch)
            XCTAssertFalse(module.label.isEmpty)
            let done = app.buttons["story.cinema.done"]
            waitHittable(done); done.tap()

            let jobs = app.buttons["story.settings.activity"]
            revealForTap(jobs, in: scroll); jobs.tap()
            let budget = app.buttons["story.activity.budget"]
            revealForTap(budget, in: app.collectionViews.firstMatch); budget.tap()
            let strategy = app.descendants(matching: .any)["story.world.strategy"].firstMatch
            XCTAssertTrue(strategy.waitForExistence(timeout: 10))
            for title in ["请求策略与模型", "任务与用量"] {
                let back = app.navigationBars[title].buttons.firstMatch
                waitHittable(back); back.tap()
            }
            let visuals = app.buttons["story.settings.characterVisuals"]
            revealForTap(visuals, in: scroll); visuals.tap()
            let auto = app.descendants(matching: .any)["story.settings.autoFirstPortrait"].firstMatch
            XCTAssertTrue(auto.waitForExistence(timeout: 10))
            let close = app.buttons["story.visuals.close"]
            waitHittable(close); close.tap()
            waitHittable(settings)
            XCTAssertFalse(app.buttons["story.handDeck.close"].exists)
        }
    }

    @MainActor func testStoryHandFanTravelsToOneCardThenBackAndDrawsTheIndicatedPerson() {
        withFixture(v1Fixture: "legacyHand") { app in
            openHandFixtureStory(app)
            let orb = app.buttons["story.floatingOrb.button"]
            let open = app.buttons["story.floatingOrb.characterDeck"]
            let draw = app.buttons["story.handDeck.drawFocused"]
            waitHittable(orb)
            orb.tap()
            waitHittable(open)
            open.tap()
            waitHittable(draw)
            @MainActor func expectIndex(_ index: Int) {
                let value = NSPredicate(format: "value CONTAINS %@", "第 \(index) 张，共 3 张")
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: value, object: draw)], timeout: 10), .completed)
            }
            @MainActor func drag(_ dx: CGFloat, _ dy: CGFloat) {
                let center = draw.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let start = center.withOffset(CGVector(dx: app.frame.midX - draw.frame.midX, dy: 165))
                start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)),
                            withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            expectIndex(1)
            drag(-78, 0)
            expectIndex(2)
            drag(78, 0)
            expectIndex(1)
            drag(-78, 0)
            expectIndex(2)
            drag(5, -110)
            let flip = app.buttons["story.handDeck.flipDrawn"]
            waitHittable(flip)
            flip.tap()
            let back = app.descendants(matching: .any)["story.handDeck.back"]
            waitHittable(back)
            XCTAssertTrue(back.label.contains("桥边旧识"))
        }
    }

    @MainActor func testStoryLegacyHandShowsUnclassifiedCardsAndRemembersCommonChoice() {
        withFixture(v1Fixture: "legacyHand") { app in
            openHandFixtureStory(app)
            let orb = app.buttons["story.floatingOrb.button"]
            let open = app.buttons["story.floatingOrb.characterDeck"]
            let common = app.buttons["story.handDeck.scope.common"]
            let all = app.buttons["story.handDeck.scope.collection"]
            let draw = app.buttons["story.handDeck.drawFocused"]
            let next = app.buttons["story.handDeck.next"]
            let close = app.buttons["story.handDeck.close"]
            waitHittable(orb); orb.tap()
            waitHittable(open); open.tap()
            waitHittable(all)
            XCTAssertTrue(all.isSelected)
            XCTAssertEqual(all.label, "全部手牌，3 张")
            XCTAssertEqual(common.label, "常用，1 张")
            waitHittable(draw); draw.tap()
            waitHittable(next); next.tap()
            waitHittable(app.buttons["story.handDeck.person"])
            let flip = app.buttons["story.handDeck.flipDrawn"]
            waitHittable(flip); flip.tap()
            let back = app.descendants(matching: .any)["story.handDeck.back"]
            waitHittable(back)
            XCTAssertTrue(back.label.contains("桥边旧识"))
            let putBack = app.buttons["story.handDeck.returnToHand"]
            waitHittable(putBack); putBack.tap()
            waitHittable(common); common.tap()
            waitHittable(close); close.tap()
            waitHittable(orb); orb.tap()
            waitHittable(open); open.tap()
            waitHittable(common)
            XCTAssertTrue(common.isSelected)
            waitHittable(draw); draw.tap()
            waitHittable(flip)
            XCTAssertFalse(next.exists)
            waitHittable(putBack); putBack.tap()
            waitHittable(all); all.tap()
            waitHittable(draw); draw.tap()
            waitHittable(next)
        }
    }

    @MainActor func testStoryHandDeckDoubleTapOpensPortraitWithoutChangingTheaterTheme() {
        withFixture(v1Fixture: "handDeck") { app in
            let libraryScheme = app.staticTexts["ui.fixture.shelf.scheme"]
            let deckScheme = app.staticTexts["ui.fixture.handDeck.scheme"]
            let style = app.buttons["story.session.styleControl"]
            let expectedStyle = "排版字体与视觉风格，当前 宣纸青墨 · 烟岚落叶"
            let orb = app.buttons["story.floatingOrb.button"]
            XCTContext.runActivity(named: "从探索进入合成故事，手动选择浅色剧场") { _ in
                let explore = app.buttons["library.tab.explore"]
                waitHittable(explore); explore.tap()
                let hub = app.buttons["library.planned.entry.aiStory"]
                revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
                let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                    "story.session.item.", "合成旅人")).firstMatch
                XCTAssertTrue(story.waitForExistence(timeout: 10))
                revealSetting(story, app, in: app.scrollViews.firstMatch); story.tap()
                waitHittable(style); style.tap()
                let done = app.buttons["story.style.close"]
                waitHittable(done)
                let light = app.buttons["story.style.preset.2"]
                revealSetting(light, app, in: app.scrollViews.firstMatch)
                XCTAssertTrue(light.label.contains("东方山海"))
                light.tap(); done.tap()
                let applied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    style.exists && style.isHittable && style.label == expectedStyle && libraryScheme.exists
                        && (libraryScheme.value as? String)?.hasPrefix("light|") == true
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed)
                XCTAssertEqual(style.label, expectedStyle)
                XCTAssertFalse(deckScheme.exists)
            }
            guard let baseline = libraryScheme.value as? String, baseline.hasPrefix("light|") else {
                XCTFail("选中的浅色剧场没有生效")
                return
            }
            let draw = app.buttons["story.handDeck.drawFocused"]
            let closeDeck = app.buttons["story.handDeck.close"]
            let front = app.descendants(matching: .any)["story.card.front"]
            let back = app.descendants(matching: .any)["story.handDeck.back"]
            let flip = app.buttons["story.handDeck.flipDrawn"]
            let redraw = app.buttons["story.handDeck.regeneratePortrait"]
            let closeImage = app.buttons["story.illustration.close"]
            let next = app.buttons["story.handDeck.next"]
            let checkFront: (String) -> Void = { action in
                // Both characters use the same card view. Check the selected character's
                // actual portrait action before sending a gesture to its face.
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    front.exists && front.isHittable && redraw.exists && redraw.label == action
                        && flip.exists && flip.label == "翻面"
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
                XCTAssertEqual(redraw.label, action)
                XCTAssertEqual(flip.label, "翻面")
                XCTAssertFalse(back.exists)
                XCTAssertFalse(closeImage.exists)
            }
            XCTContext.runActivity(named: "抽取有立绘的角色，深色只出现在手牌中") { _ in
                waitHittable(orb); orb.tap()
                let open = app.buttons["story.floatingOrb.characterDeck"]
                waitHittable(open); open.tap()
                waitHittable(draw)
                XCTAssertEqual(deckScheme.value as? String, "dark")
                XCTAssertEqual(libraryScheme.value as? String, baseline)
                draw.tap()
                waitHittable(next)
                checkFront("重画")
            }
            XCTContext.runActivity(named: "轻点后保持正面，双击才打开完整立绘") { _ in
                front.tap()
                XCTAssertFalse(closeImage.waitForExistence(timeout: 1), "轻点不应打开大图")
                XCTAssertFalse(back.exists)
                XCTAssertEqual(flip.label, "翻面")
                XCTAssertTrue(front.isHittable)
                Self.captureEvidence(app, testName: name, stage: "deck-after-single-tap")
                front.doubleTap()
                waitHittable(closeImage)
                let image = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "剧情插画")).firstMatch
                XCTAssertTrue(image.waitForExistence(timeout: 10))
                XCTAssertGreaterThan(image.frame.width, 0)
                XCTAssertGreaterThan(image.frame.height, 0)
                XCTAssertEqual(libraryScheme.value as? String, baseline)
                Self.captureEvidence(app, testName: name, stage: "deck-full-portrait")
                closeImage.tap()
                checkFront("重画")
            }
            XCTContext.runActivity(named: "翻面按钮和背面双击可用，无立绘的角色双击仍可翻面") { _ in
                waitHittable(flip); flip.tap()
                waitHittable(back)
                XCTAssertTrue(back.label.contains("合成旅人"))
                waitHittable(app.buttons["story.handDeck.fullProfile"])
                XCTAssertEqual(flip.label, "正面")
                XCTAssertFalse(front.exists)
                back.doubleTap()
                checkFront("重画")
                waitHittable(next); next.tap()
                checkFront("绘制")
                front.doubleTap()
                waitHittable(back)
                XCTAssertTrue(back.label.contains("留白访客"))
                waitHittable(app.buttons["story.handDeck.fullProfile"])
                XCTAssertFalse(closeImage.exists)
                XCTAssertEqual(flip.label, "正面")
                XCTAssertEqual(deckScheme.value as? String, "dark")
                XCTAssertEqual(libraryScheme.value as? String, baseline)
            }
            XCTContext.runActivity(named: "在场又同行只占一张手牌，故人与未公开人物均不混入手牌") { _ in
                waitHittable(next); next.tap()
                checkFront("重画")
                let roster = app.buttons["story.handDeck.people"]
                waitHittable(roster); roster.tap()
                let count = app.staticTexts["story.people.count"]
                let waitCount: (String) -> Void = { expected in
                    let correct = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                        count.exists && count.label == expected
                    }, object: nil)
                    XCTAssertEqual(XCTWaiter.wait(for: [correct], timeout: 10), .completed)
                }
                waitCount("3 人")
                let field = app.textFields["story.people.search"]
                waitHittable(field); field.tap(); field.typeText("lantern")
                waitCount("1 人")
                let found = app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "story.people.person.", "灯前旧友"
                )).firstMatch
                XCTAssertTrue(found.waitForExistence(timeout: 10))
                XCTAssertTrue(found.label.contains("确认离世"))
                XCTAssertFalse(app.staticTexts["未曾登场"].exists)
                let done = app.buttons["story.people.done"]
                waitHittable(done); done.tap()
                checkFront("重画")
            }
            XCTContext.runActivity(named: "归位收牌后保持原剧场风格，快捷菜单可再次打开") { _ in
                let putBack = app.buttons["story.handDeck.returnToHand"]
                waitHittable(putBack); putBack.tap()
                waitHittable(draw)
                XCTAssertFalse(back.exists)
                waitHittable(closeDeck); closeDeck.tap()
                waitHittable(orb)
                XCTAssertFalse(deckScheme.exists)
                XCTAssertFalse(draw.exists)
                XCTAssertEqual(libraryScheme.value as? String, baseline)
                XCTAssertEqual(style.label, expectedStyle)
                orb.tap()
                waitHittable(app.buttons["story.floatingOrb.extensions"])
                orb.tap()
                XCTAssertEqual(app.state, .runningForeground)
            }
        }
    }

    // A source inspection must leave the live author's control exactly as
    // the reader left it. Neither the long press nor dismissal is a tap.
    @MainActor func testStoryMixedPanelsRevealAndInspectSourceWithoutResettingThePage() {
        withFixture(v1Fixture: "mixedPanels") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "story.session.item.", "合成看潮人")).element
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealForTap(row, in: app.scrollViews.firstMatch); row.tap()
            let prose = app.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            let buttons = app.webViews.buttons
            let reveal = buttons["查看心语"]
            XCTAssertTrue(reveal.waitForExistence(timeout: 60))
            revealForTap(reveal, in: prose)
            XCTAssertFalse(buttons["再等潮落"].exists)
            reveal.tap()
            let thought = buttons["再等潮落"]
            waitHittable(thought); thought.tap()
            waitHittable(reveal)
            // WebKit may expose a nested summary as one button with its title
            // announced twice. Neither of the individual span buttons is the disclosure.
            let title = "港口行记"
            let journal = buttons.matching(NSPredicate(
                format: "label == %@ OR label == %@", title, "\(title), \(title)"
            )).firstMatch
            XCTAssertFalse(app.webViews.staticTexts["帆影归来"].exists)
            revealForTap(journal, in: prose); journal.tap()
            XCTAssertTrue(app.webViews.staticTexts["帆影归来"].waitForExistence(timeout: 10))
            let lamp = buttons["点灯 0 次"]
            revealForTap(lamp, in: prose); lamp.tap()
            let lit = buttons["点灯 1 次"]
            waitHittable(lit)
            XCTAssertFalse(app.staticTexts["前端视图"].exists)
            XCTAssertFalse(app.buttons["story.htmlBlock.mode.source"].exists)
            lit.press(forDuration: 1)
            let source = app.buttons["查看源码"]
            waitHittable(source); source.tap()
            let copy = app.buttons["story.htmlBlock.copySource"]
            waitHittable(copy); copy.tap()
            XCTAssertEqual(copy.label, "已复制")
            let done = app.buttons["story.htmlBlock.mode.render"]
            waitHittable(done); done.tap()
            waitHittable(lit); lit.tap()
            waitHittable(buttons["点灯 2 次"])
            XCTAssertTrue(app.webViews.staticTexts["帆影归来"].exists)
        }
    }

    @MainActor func testStoryHTMLChoiceFillsAndReplacesDraftWithoutSending() {
        withFixture(v1Fixture: "inlineChoice") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "story.session.item.", "合成守灯人")).element
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealForTap(row, in: app.scrollViews.firstMatch)
            let originalID = row.identifier
            XCTAssertEqual(row.value as? String, "序幕")
            row.tap()

            let prose = app.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            let composer = app.descendants(matching: .any)["story.action.input"]
            let options = app.webViews.buttons
            @MainActor func waitForChoice() {
                // A WebView can be in the AX tree while WebContent is still
                // launching. Require the real card to finish layout first.
                XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
                let progress = app.staticTexts.matching(NSPredicate(format: "label == %@", "正在排版前端视图…")).firstMatch
                let laidOut = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: progress)
                let start = ContinuousClock.now
                XCTAssertEqual(XCTWaiter.wait(for: [laidOut], timeout: 60), .completed)
                print("INLINE_CHOICE stage=layout elapsed=\(start.duration(to: ContinuousClock.now))")
                XCTAssertTrue(options["听潮"].waitForExistence(timeout: 10))
            }
            waitHittable(composer)
            XCTAssertTrue(app.buttons["story.action.configureModel"].waitForExistence(timeout: 10))
            waitForChoice()
            let tide = "我停在岸边听潮。"
            let lighthouse = "我沿石阶走向灯塔。"
            let select: (String, String) -> Void = { title, expected in
                let button = options[title]
                self.revealForTap(button, in: prose)
                button.tap()
                // The button changes only after generate() receives the native reply.
                let receipt = options["已选" + title]
                let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    receipt.exists && composer.exists && (composer.value as? String) == expected
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed, title)
                XCTAssertEqual(composer.value as? String, expected)
                XCTAssertTrue(composer.isHittable)
                XCTAssertFalse(app.alerts.firstMatch.exists)
                XCTAssertFalse(app.navigationBars["卡片提供的草稿"].exists)
                for label in ["放入草稿", "替换草稿", "另起一行追加"] {
                    XCTAssertFalse(app.buttons[label].exists, label)
                }
                XCTAssertFalse(app.descendants(matching: .any)["story.streaming.card"].exists)
                XCTAssertFalse(app.descendants(matching: .any)["story.turns.list"].exists)
            }

            XCTContext.runActivity(named: "轻点网页选项直接填写，改选只保留最新一项") { _ in
                select("听潮", tide)
                XCTAssertFalse(app.keyboards.firstMatch.exists)
                select("访灯", lighthouse)
                Self.captureEvidence(app, testName: name, stage: "story-inline-choice")
            }
            let edited = lighthouse + "“482”"
            XCTContext.runActivity(named: "手写内容保留，再次改选只更新新的一行") { _ in
                composer.tap()
                let expand = app.buttons["story.action.expandDraft"]
                waitHittable(expand); expand.tap()
                let editor = app.textViews["story.action.longText"]
                waitHittable(editor)
                XCTAssertEqual(editor.value as? String, lighthouse)
                let dialogue = app.buttons["“ 对白 ”"]
                waitHittable(dialogue); dialogue.tap()
                editor.typeText("482")
                XCTAssertEqual(editor.value as? String, edited)
                let close = app.navigationBars["本幕草稿"].buttons["收起"]
                waitHittable(close); close.tap()
                waitHittable(composer)
                XCTAssertEqual(composer.value as? String, edited)
                select("听潮", edited + "\n" + tide)
                select("访灯", edited + "\n" + lighthouse)
                Self.captureEvidence(app, testName: name, stage: "story-inline-edited")
            }
            XCTContext.runActivity(named: "作者暂时收起选项时恢复原生栏，重新接管不清空手写草稿") { _ in
                let fallback = app.buttons["story.suggestions.choice.0"]
                let pause = options["暂停选项"]
                revealForTap(pause, in: prose)
                XCTAssertFalse(fallback.exists)
                pause.tap()
                XCTAssertTrue(fallback.waitForExistence(timeout: 10))
                XCTAssertEqual(fallback.label, "行动建议 1：先在岸上等等")
                XCTAssertEqual(composer.value as? String, edited + "\n" + lighthouse)
                let restore = options["恢复选项"]
                revealForTap(restore, in: prose); restore.tap()
                let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: fallback)
                XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 10), .completed)
                XCTAssertTrue(options["已选访灯"].waitForExistence(timeout: 10))
                XCTAssertEqual(composer.value as? String, edited + "\n" + lighthouse)
                XCTAssertFalse(app.descendants(matching: .any)["story.streaming.card"].exists)
            }
            let back = app.buttons["story.nav.back"]
            waitHittable(back); back.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealForTap(row, in: app.scrollViews.firstMatch)
            XCTAssertEqual(row.identifier, originalID)
            XCTAssertEqual(row.value as? String, "序幕")
            row.tap()
            waitForChoice()
            waitHittable(composer)
            XCTAssertEqual(composer.value as? String, edited + "\n" + lighthouse)
            for id in ["story.turns.loading", "story.turns.error", "story.turns.list",
                       "story.turn.narration.1", "story.streaming.card"] {
                XCTAssertFalse(app.descendants(matching: .any)[id].exists, id)
            }
        }
    }

    @MainActor func testStoryOrbDragAcrossLeadingEdgeDoesNotNavigate() {
        withFixture(v1Fixture: "orbDrag") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "story.session.item.", "合成渡客")).element
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealForTap(row, in: app.scrollViews.firstMatch)
            let originalID = row.identifier
            XCTAssertEqual(row.value as? String, "序幕")
            row.tap()

            let header = app.descendants(matching: .any)["story.session.role"]
            let composer = app.descendants(matching: .any)["story.action.input"]
            let prose = app.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            let orb = app.buttons["story.floatingOrb.button"]
            let menuItem = app.buttons["story.floatingOrb.extensions"]
            let draft = "8031"
            waitHittable(composer); composer.tap()
            let expand = app.buttons["story.action.expandDraft"]
            waitHittable(expand); expand.tap()
            let editor = app.textViews["story.action.longText"]
            waitHittable(editor); editor.tap(); editor.typeText(draft)
            XCTAssertEqual(editor.value as? String, draft)
            let close = app.navigationBars["本幕草稿"].buttons["收起"]
            waitHittable(close); close.tap()
            waitHittable(composer)
            waitHittable(orb)

            let screen = app.windows.firstMatch.frame
            let travel = screen.width * 0.75
            let assertDocked: (Bool) -> Void = { right in
                let docked = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    guard orb.exists, orb.isHittable, !menuItem.exists else { return false }
                    let frame = orb.frame
                    let gap = right ? screen.maxX - frame.maxX : frame.minX - screen.minX
                    return abs(gap) < frame.width / 2
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [docked], timeout: 10), .completed)
                XCTAssertTrue(header.label.contains("合成渡客"))
                XCTAssertTrue(composer.isHittable)
                XCTAssertEqual(composer.value as? String, draft)
                XCTAssertFalse(menuItem.exists)
            }
            assertDocked(false)
            let leading = orb.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            let origin = leading.screenPoint
            XCTAssertTrue(orb.frame.contains(origin))
            XCTAssertTrue(screen.contains(origin))
            XCTAssertLessThan(origin.x - screen.minX, 28)
            XCTContext.runActivity(named: "从左缘悬浮球拖到右侧，再拖回左侧") { _ in
                leading.press(forDuration: 0.1, thenDragTo: leading.withOffset(CGVector(dx: travel, dy: 0)),
                              withVelocity: .slow, thenHoldForDuration: 0.2)
                assertDocked(true)
                Self.captureEvidence(app, testName: name, stage: "story-orb-right")
                let trailing = orb.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
                trailing.press(forDuration: 0.1, thenDragTo: trailing.withOffset(CGVector(dx: -travel, dy: 0)),
                               withVelocity: .slow, thenHoldForDuration: 0.2)
                assertDocked(false)
                orb.tap()
                waitHittable(menuItem)
                waitHittable(orb); orb.tap()
                assertDocked(false)
                Self.captureEvidence(app, testName: name, stage: "story-orb-left")
            }

            // Repeat the same horizontal swipe from the same x, choosing the larger
            // clear interval between the status bar, the docked orb and the composer.
            let back = app.buttons["story.nav.back"]
            waitHittable(back)
            XCTAssertTrue(prose.waitForExistence(timeout: 10))
            let viewport = prose.frame.intersection(screen)
            let top = max(viewport.minY, back.frame.maxY)
            let bottom = min(viewport.maxY, composer.frame.minY)
            let tab = orb.frame
            let y = tab.minY - top > bottom - tab.maxY ? (top + tab.minY) / 2 : (tab.maxY + bottom) / 2
            let edge = prose.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: origin.x - prose.frame.minX, dy: y - prose.frame.minY))
            XCTAssertTrue(viewport.contains(edge.screenPoint))
            XCTAssertFalse(tab.contains(edge.screenPoint))
            XCTAssertEqual(edge.screenPoint.x, origin.x, accuracy: 1)
            XCTAssertLessThan(edge.screenPoint.x - viewport.minX, 28)
            edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: travel, dy: 0)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealForTap(row, in: app.scrollViews.firstMatch)
            XCTAssertEqual(row.identifier, originalID)
            XCTAssertEqual(row.value as? String, "序幕")
            XCTAssertFalse(orb.exists)
            row.tap()
            waitHittable(composer)
            assertDocked(false)
        }
    }

    @MainActor func testV1TheaterStyleEntryIsolatesTwoSessionsAndRestoresExplicitFollow() {
        withFixture(v1Fixture: "seedStoryPair") { app in
            let enterHub = {
                let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "UITest-Short-B")).firstMatch
                XCTAssertTrue(book.waitForExistence(timeout: 10))
                let explore = app.buttons["library.tab.explore"]
                self.waitHittable(explore); explore.tap()
                let story = app.buttons["library.planned.entry.aiStory"]
                self.revealSetting(story, app, in: app.scrollViews.firstMatch); story.tap()
            }
            let style = app.buttons["story.session.styleControl"]
            let assertStyle: (String) -> Void = { expected in
                self.waitHittable(style)
                XCTAssertEqual(style.label, "排版字体与视觉风格，当前 \(expected)")
            }
            var rowIDs: [String: String] = [:]
            let enterRole: (String) -> Void = { role in
                let scroll = app.scrollViews.firstMatch
                let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                    "story.session.item.", "继续故事，UITest-Short-B，原创角色 · \(role)")).element
                XCTAssertTrue(row.waitForExistence(timeout: 10))
                self.revealSetting(row, app, in: scroll)
                for _ in 0..<4 where scroll.exists && row.frame.maxY > scroll.frame.maxY - 24 {
                    scroll.swipeUp(velocity: .slow)
                }
                self.waitHittable(row)
                if let id = rowIDs[role] { XCTAssertEqual(row.identifier, id) }
                else { rowIDs[role] = row.identifier }
                row.tap()
                let header = app.descendants(matching: .any)["story.session.role"]
                XCTAssertTrue(header.waitForExistence(timeout: 10)); XCTAssertTrue(header.label.contains(role))
            }
            let back = app.buttons["story.nav.back"]
            let choose: (Int, String) -> Void = { index, title in
                style.tap()
                let done = app.buttons["story.style.close"]
                self.waitHittable(done)
                let preset = app.buttons["story.style.preset.\(index)"]
                self.revealSetting(preset, app, in: app.scrollViews.firstMatch)
                XCTAssertTrue(preset.label.contains(title)); preset.tap(); done.tap()
            }
            let automatic = "随世界 · 素纸"
            let celestial = "暗夜黄铜 · 斜雨微雾", orbit = "深空冷蓝 · 深空星轨"
            enterHub()
            // The neutral short text starts in its automatic style. Choosing a
            // preset in one session must not change the other session's default.
            enterRole("合成甲"); assertStyle(automatic)
            choose(0, "浑仪暗夜"); assertStyle(celestial); back.tap()
            enterRole("合成乙"); assertStyle(automatic)
            choose(0, "浑仪暗夜"); assertStyle(celestial)
            XCTAssertNotEqual(rowIDs["合成甲"], rowIDs["合成乙"])
            choose(3, "深空科幻"); assertStyle(orbit); back.tap()
            enterRole("合成甲"); assertStyle(celestial)
            choose(1, "跟随书架"); assertStyle("默认风格")

            app.terminate(); XCTAssertEqual(app.state, .notRunning)
            app.launchEnvironment.removeValue(forKey: "YUEJING_UI_TEST_V1") // Never seed on reopen.
            app.launch()
            enterHub()
            enterRole("合成乙"); assertStyle(orbit); back.tap()
            enterRole("合成甲"); assertStyle("默认风格")
        }
    }

    @MainActor func testV1ShelfRoutesAndStoryDraftWithoutSending() {
        withFixture(v1Fixture: "folioDraft") { app in
            let shelf = app.buttons["library.tab.shelf"]
            waitHittable(shelf)
            XCTAssertFalse(app.buttons["library.sidebar.open"].exists)
            waitHittable(app.buttons["导入书籍"])
            let settings = app.buttons["library.tab.settings"]
            waitHittable(settings); settings.tap()
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore); explore.tap()
            let story = app.buttons["library.planned.entry.aiStory"]
            revealSetting(story, app, in: app.scrollViews.firstMatch); story.tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "story.session.item.", "青禾")).element
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealSetting(row, app, in: app.scrollViews.firstMatch); row.tap()
            let expected = "问阿宁：你是亲眼看见的，还是听别人说的？"
            let draft = app.descendants(matching: .any)["story.action.input"]
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
            waitHittable(draft)
            XCTAssertEqual(draft.placeholderValue, "写下你的行动或台词…")
            XCTAssertNotEqual(draft.value as? String, expected)
            let choice = app.buttons.matching(NSPredicate(format: "label == %@", "行动建议 1：" + expected)).element
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            let prose = app.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            revealSetting(choice, app, in: prose); choice.tap()
            XCTAssertEqual(draft.value as? String, expected)
            XCTAssertFalse(app.descendants(matching: .any)["story.turn.narration.1"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["story.streaming.card"].exists)
        }
    }

    @MainActor func testStoryDraftEditorPreservesUnsentChangesOnReopen() {
        withFixture(v1Fixture: "folioDraft") { app in
            let explore = app.buttons["library.tab.explore"]
            waitHittable(explore)
            waitHittable(app.buttons["导入书籍"])
            Self.captureEvidence(app, testName: name, stage: "story-shelf")
            explore.tap()
            let hub = app.buttons["library.planned.entry.aiStory"]
            revealSetting(hub, app, in: app.scrollViews.firstMatch); hub.tap()
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                "story.session.item.", "继续故事，UITest-Folio，原著角色 · 青禾")).element
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealSetting(row, app, in: app.scrollViews.firstMatch)
            let originalID = row.identifier
            XCTAssertEqual(row.value as? String, "序幕")
            row.tap()

            let choice = app.buttons["story.suggestions.choice.0"]
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            let prose = app.scrollViews.containing(.any, identifier: "story.session.role").firstMatch
            revealSetting(choice, app, in: prose)
            let suggestion = "问阿宁：你是亲眼看见的，还是听别人说的？"
            XCTAssertEqual(choice.label, "行动建议 1：" + suggestion)
            let tab = app.buttons["story.floatingOrb.button"]
            waitHittable(tab)
            XCTAssertGreaterThanOrEqual(tab.frame.width, 44)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
            Self.captureEvidence(app, testName: name, stage: "story-before-editing")
            tab.tap()
            let extensions = app.buttons["story.floatingOrb.extensions"]
            waitHittable(extensions)
            XCTAssertEqual(extensions.label, "插件与任务")
            tab.tap()
            XCTAssertFalse(extensions.exists)
            waitHittable(choice)
            choice.tap()

            let composer = app.descendants(matching: .any)["story.action.input"]
            let expand = app.buttons["story.action.expandDraft"]
            let editor = app.textViews["story.action.longText"]
            let close = app.navigationBars["本幕草稿"].buttons["收起"]
            waitHittable(expand)
            XCTAssertEqual(composer.value as? String, suggestion)
            waitHittable(tab)
            XCTAssertLessThanOrEqual(tab.frame.maxY, composer.frame.minY)
            expand.tap()
            waitHittable(editor)
            XCTAssertEqual(editor.label, "本幕草稿")
            XCTAssertEqual(editor.value as? String, suggestion)
            // The insertion control uses the real UITextView selection. This
            // exercises write-back without relying on a simulator Chinese IME.
            let dialogue = app.buttons["“ 对白 ”"]
            waitHittable(dialogue); dialogue.tap()
            let edited = suggestion + "“”"
            XCTAssertEqual(editor.value as? String, edited)
            Self.captureEvidence(app, testName: name, stage: "story-draft-dialogue")
            waitHittable(close); close.tap()
            waitHittable(composer)
            XCTAssertFalse(editor.exists)
            XCTAssertEqual(composer.value as? String, edited)
            XCTAssertFalse(app.descendants(matching: .any)["story.streaming.card"].exists)

            let back = app.buttons["story.nav.back"]
            waitHittable(back); back.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            revealSetting(row, app, in: app.scrollViews.firstMatch)
            XCTAssertEqual(row.identifier, originalID)
            XCTAssertEqual(row.value as? String, "序幕")
            row.tap()
            // Wait for the opening choices to return before checking for no
            // saved turn. An empty, still-loading transcript is not evidence.
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            waitHittable(composer)
            XCTAssertEqual(composer.value as? String, edited)
            composer.tap()
            waitHittable(expand); expand.tap()
            waitHittable(editor)
            XCTAssertEqual(editor.value as? String, edited)
            waitHittable(close); close.tap()
            waitHittable(composer)
            XCTAssertEqual(composer.value as? String, edited)
            for id in ["story.turns.loading", "story.turns.error", "story.turns.list",
                       "story.turn.narration.1", "story.streaming.card"] {
                XCTAssertFalse(app.descendants(matching: .any)[id].exists, id)
            }
        }
    }

    @MainActor func testDirectoryPagingCurrentChapterAndReentryAfterSettings() {
        withFixture { app in
            open("UITest-Long-A", app); openDirectory(app)
            scrollTo(app.buttons["下一组"], in: app.tables.firstMatch)
            app.buttons["下一组"].tap()
            let chapter = app.buttons["reader.chapter.32"]
            waitHittable(chapter); chapter.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_33", app).waitForExistence(timeout: 10))
            showTools(app); openSettings(app)
            app.buttons["reader.spacing.increase"].tap(); closePanel(app)
            openDirectory(app)
            XCTAssertTrue(chapter.waitForExistence(timeout: 10))
            XCTAssertEqual(chapter.value as? String, "当前章节")
            closePanel(app); exitReader(app)
            open("UITest-Long-A", app); openDirectory(app)
            XCTAssertTrue(chapter.waitForExistence(timeout: 10))
            XCTAssertEqual(chapter.value as? String, "当前章节")
            closePanel(app)
        }
    }

    @MainActor func testFullViewportStaysStableAndLongAndShortBookLastLinesFit() {
        withFixture { app in
            open("UITest-Short-B", app)
            let frame = viewport(app).frame, screen = app.windows.firstMatch.frame
            XCTAssertLessThanOrEqual(frame.minY - screen.minY, 65)
            XCTAssertLessThanOrEqual(screen.maxY - frame.maxY, 50)
            viewport(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertFalse(app.buttons["reader.tools.settings"].isHittable)
            assertSameFrame(viewport(app).frame, frame)
            let last = endMarker("UI-END-B", app)
            XCTAssertTrue(last.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(last.frame.minY, frame.minY - 0.5)
            XCTAssertLessThanOrEqual(last.frame.maxY, frame.maxY + 0.5)
            showTools(app); assertSameFrame(viewport(app).frame, frame)
            openSettings(app); closePanel(app)
            assertSameFrame(viewport(app).frame, frame)
            exitReader(app); open("UITest-Long-A", app); openDirectory(app)
            scrollTo(app.buttons["下一组"], in: app.tables.firstMatch); app.buttons["下一组"].tap()
            let finalChapter = app.buttons["reader.chapter.39"]
            scrollTo(finalChapter, in: app.tables.firstMatch); finalChapter.tap()
            XCTAssertTrue(endMarker("UI-END-A", app).waitForExistence(timeout: 10))
            // The final nonempty fixture line is UI-END-A. Inspect the visible final canvas's
            // trailing geometry, not just an offscreen AX marker or the whole tall cell's top.
            for _ in 0..<8 {
                if let end = visibleCanvases(app).last(where: { $0.label.contains("UI-END-A") }),
                   end.frame.maxY <= viewport(app).frame.maxY + 0.5 { break }
                viewport(app).swipeUp(velocity: .slow)
            }
            guard let end = visibleCanvases(app).last(where: { $0.label.contains("UI-END-A") }) else {
                XCTFail("Long-book EOF canvas never entered the viewport"); return
            }
            XCTAssertLessThanOrEqual(end.frame.maxY, viewport(app).frame.maxY + 0.5)
            XCTAssertGreaterThan(end.frame.maxY, viewport(app).frame.minY + 44)
        }
    }

    // Independent of reader panels, developer diagnostics and a second launch.
    @MainActor func testTavernComponentNoticesExpandFromSettingsAndReturn() {
        withFixture(v1Fixture: "appearance") { app in
            let settings = app.buttons["library.tab.settings"]
            waitHittable(settings)
            settings.tap()
            openShelfLicense(app)
            let components = app.buttons["library.license.story"]
            revealForTap(components, in: app.scrollViews.firstMatch)
            components.tap()
            let back = app.navigationBars["剧场网页组件"].buttons.firstMatch
            waitHittable(back)

            let list = app.scrollViews.firstMatch
            let lodash = list.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", "lodash ")).firstMatch
            // The list loads on demand. A component can be outside the initial viewport.
            revealForTap(lodash, in: list)
            let notice = list.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "OpenJS Foundation")).firstMatch
            XCTAssertFalse(notice.exists)
            lodash.tap()
            XCTAssertTrue(notice.waitForExistence(timeout: 5), "展开 Lodash 后应显示它的原始许可正文")
            waitHittable(back)
            back.tap()
            waitHittable(components)
            returnFromShelfLicense(app)
        }
    }

    @MainActor func testRepeatedPanelsAndAuxiliarySheetsReturnOnlyToReading() {
        withFixture { app in
            let mode = openDeveloperSwitch(app)
            guard let original = mode.value as? String, ["0", "1"].contains(original) else {
                XCTFail("Expected a readable developer mode switch"); return
            }
            // The UUID isolates the books, not the App's persisted display preference.
            addTeardownBlock { @MainActor () async in
                app.launch()
                defer { app.terminate() }
                let restored = self.openDeveloperSwitch(app)
                if restored.value as? String != original { restored.tap() }
                XCTAssertEqual(restored.value as? String, original)
            }
            if original == "1" { mode.tap() }
            XCTAssertEqual(mode.value as? String, "0")
            let imports = app.buttons["library.importDiagnostics"]
            XCTAssertFalse(imports.exists)
            checkShelfAbout(app)
            revealSetting(mode, app, in: app.scrollViews.firstMatch); mode.tap()
            XCTAssertEqual(mode.value as? String, "1")

            app.terminate(); app.launch() // Same fixture UUID, no preference launch override.
            XCTAssertEqual(openDeveloperSwitch(app).value as? String, "1")
            checkShelfAbout(app)
            revealSetting(imports, app, in: app.scrollViews.firstMatch); imports.tap()
            let importPage = app.navigationBars["流畅度与导入诊断"]
            waitHittable(importPage.buttons.firstMatch); importPage.buttons.firstMatch.tap()
            waitHittable(app.buttons["library.tab.shelf"]); app.buttons["library.tab.shelf"].tap()
            open("UITest-Long-A", app)
            let frame = viewport(app).frame
            let directory = app.buttons["reader.tools.directory"]
            let settings = app.buttons["reader.tools.settings"]
            waitHittable(directory)
            waitHittable(settings)
            XCTAssertFalse(app.buttons["reader.tools.expand"].exists)
            XCTAssertFalse(app.buttons["reader.tools.collapse"].exists)
            XCTAssertFalse(app.buttons["reader.tools.returnFromSearch"].exists)
            XCTAssertGreaterThanOrEqual(directory.frame.width, 44)
            XCTAssertGreaterThanOrEqual(directory.frame.height, 44)
            XCTAssertGreaterThanOrEqual(settings.frame.width, 44)
            XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
            let chapterContext = app.staticTexts["reader.tools.chapterContext"]
            XCTAssertTrue(chapterContext.exists)
            XCTAssertFalse(chapterContext.label.contains("UITest-Long-A"))
            let initialDirectoryFrame = directory.frame
            let initialSettingsFrame = settings.frame
            assertSameFrame(viewport(app).frame, frame)
            for _ in 0..<3 {
                openSettings(app); closePanel(app)
                openDirectory(app); closePanel(app)
            }
            assertSameFrame(viewport(app).frame, frame)
            assertSameFrame(directory.frame, initialDirectoryFrame)
            assertSameFrame(settings.frame, initialSettingsFrame)
            openSettings(app)
            let entry = app.buttons["reader.info.diagnostics"]
            revealSetting(entry, app)
            assertNoReaderAbout(app)
            entry.tap()
            let done = app.buttons["reader.info.close"]
            waitHittable(done)
            XCTAssertTrue(app.navigationBars["本书诊断"].exists)
            done.tap()
            waitHittable(app.buttons["reader.panel.close"])
            XCTAssertFalse(app.buttons["reader.exit"].isHittable)
            closePanel(app)
            XCTAssertTrue(viewport(app).exists)
            waitHittable(app.buttons["reader.exit"])
            exitReader(app)
            openDeveloperSwitch(app).tap()
            XCTAssertEqual(mode.value as? String, "0")
            XCTAssertFalse(imports.exists)
            app.buttons["library.tab.shelf"].tap()
            open("UITest-Long-A", app); openSettings(app)
            assertNoReaderAbout(app)
            XCTAssertFalse(entry.exists)
            closePanel(app)
        }
    }

    @MainActor func testAccessibilityFontLeavesExitAndPanelControlsReachable() {
        withFixture(largeText: true) { app in
            let probe = app.staticTexts["ui.fixture.shelf.scheme"]
            XCTAssertTrue(probe.waitForExistence(timeout: 15))
            XCTAssertTrue((probe.value as? String)?.contains("accessibility") == true)
            XCTContext.runActivity(named: "大字书架 · 可滚动找到导入、搜索和目标书籍") { _ in
                let shelf = app.scrollViews.firstMatch
                let search = app.textFields["library.shelf.search"]
                let importButton = app.buttons["导入书籍"]
                revealSetting(importButton, app, in: shelf)
                XCTAssertGreaterThanOrEqual(importButton.frame.height, 44)
                revealSetting(search, app, in: shelf)
                XCTAssertTrue(search.isHittable)
                Self.captureEvidence(app, testName: name, stage: "large-text-shelf")
                open("UITest-Short-B", app)
            }
            XCTAssertGreaterThanOrEqual(app.buttons["reader.exit"].frame.height, 44)
            let dockDeadline = Date().addingTimeInterval(10)
            let directory = app.buttons["reader.tools.directory"]
            revealDockControl("reader.tools.directory", app, deadline: dockDeadline)
            XCTAssertGreaterThanOrEqual(directory.frame.width, 44)
            XCTAssertGreaterThanOrEqual(directory.frame.height, 44)
            let settings = app.buttons["reader.tools.settings"]
            revealDockControl("reader.tools.settings", app, deadline: dockDeadline)
            XCTAssertGreaterThanOrEqual(settings.frame.width, 44)
            XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
            XCTAssertTrue(directory.isHittable && settings.isHittable,
                          "Large text should leave both actions reachable together")
            XCTAssertFalse(app.buttons["reader.tools.expand"].exists)
            XCTAssertFalse(app.buttons["reader.tools.collapse"].exists)
            openSettings(app, sharedDeadline: dockDeadline)
            let close = app.buttons["reader.panel.close"]
            XCTAssertGreaterThanOrEqual(close.frame.height, 44)
            closePanel(app); exitReader(app, shelfBook: "UITest-Short-B")
        }
    }

    // New acceptance cases; the original six flows and budgets remain intact.
    @MainActor func testTypographySliderPresetsAndConfirmedRestore() {
        withFixture { app in
            open("UITest-Long-A", app); openSettings(app)
            let font = app.sliders["reader.font.slider"]
            revealSetting(font, app); font.adjust(toNormalizedSliderPosition: 0)
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("14"))
            XCTAssertFalse(app.buttons["reader.font.decrease"].isEnabled)
            revealSetting(font, app); font.adjust(toNormalizedSliderPosition: 1)
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("36"))
            XCTAssertFalse(app.buttons["reader.font.increase"].isEnabled)
            let spacing = app.sliders["reader.spacing.slider"]
            revealSetting(spacing, app); spacing.adjust(toNormalizedSliderPosition: 1)
            XCTAssertTrue(app.staticTexts["reader.spacing.value"].label.contains("20"))
            XCTAssertFalse(app.buttons["reader.spacing.increase"].isEnabled)
            let dark = app.buttons["reader.theme.dark"]
            revealSetting(dark, app); dark.tap()
            for preset in ["compact", "standard", "relaxed"] {
                let button = app.buttons["reader.preset.\(preset)"]
                revealSetting(button, app); button.tap()
                XCTAssertEqual(button.value as? String, "已选择")
                XCTAssertEqual(dark.value as? String, "已选择")
            }
            let restore = app.buttons["reader.typography.restore"]
            revealSetting(restore, app); restore.tap()
            let cancel = app.buttons["取消"]
            waitHittable(cancel); cancel.tap()
            XCTAssertEqual(app.buttons["reader.preset.relaxed"].value as? String, "已选择")
            restore.tap()
            let confirm = app.buttons["恢复字号与行距"]
            waitHittable(confirm); confirm.tap()
            XCTAssertEqual(app.buttons["reader.preset.standard"].value as? String, "已选择")
            XCTAssertEqual(dark.value as? String, "已选择")
            let decrease = app.buttons["reader.font.decrease"]
            revealSetting(decrease, app); decrease.tap()
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("19"))
            let standard = app.buttons["reader.preset.standard"]
            revealSetting(standard, app)
            XCTAssertEqual(standard.value as? String, "未选择")
            closePanel(app); exitReader(app)
            open("UITest-Long-A", app); openSettings(app)
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("19"))
            XCTAssertTrue(app.staticTexts["reader.spacing.value"].label.contains("7"))
            closePanel(app)
        }
    }

    @MainActor func testTypographyAndChapterSurviveProcessRelaunch() {
        withFixture { app in
            open("UITest-Long-A", app); openDirectory(app)
            scrollTo(app.buttons["下一组"], in: app.tables.firstMatch)
            app.buttons["下一组"].tap()
            let chapter = app.buttons["reader.chapter.32"]
            waitHittable(chapter); chapter.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_33", app).waitForExistence(timeout: 10))
            showTools(app); openSettings(app)
            let dark = app.buttons["reader.theme.dark"]
            revealSetting(dark, app); dark.tap()
            let relaxed = app.buttons["reader.preset.relaxed"]
            revealSetting(relaxed, app); relaxed.tap()
            closePanel(app); exitReader(app)
            open("UITest-Short-B", app); exitReader(app)
            Self.captureEvidence(app, testName: name, stage: "before-relaunch")
            // Retain this fixture UUID/database across process termination; never reset it.
            app.terminate(); app.launch()
            open("UITest-Long-A", app); openDirectory(app)
            XCTAssertTrue(chapter.waitForExistence(timeout: 10))
            XCTAssertEqual(chapter.value as? String, "当前章节")
            closePanel(app); openSettings(app)
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("24"))
            XCTAssertTrue(app.staticTexts["reader.spacing.value"].label.contains("10"))
            revealSetting(dark, app)
            XCTAssertEqual(dark.value as? String, "已选择")
            revealSetting(relaxed, app)
            XCTAssertEqual(relaxed.value as? String, "已选择")
            closePanel(app)
            Self.captureEvidence(app, testName: name, stage: "after-relaunch")
        }
    }

    @MainActor func testOtherAppRoundTripRestoresCentralTapAndWindowUpdates() {
        withFixture { app in
            open("UITest-Long-A", app)
            XCTAssertTrue(endMarker("UI_CHAPTER_1", app).exists)
            waitHittable(app.buttons["reader.exit"])
            let before = visibleCanvases(app), pid = sceneRoundTripPID(app)
            XCTAssertFalse(before.isEmpty)
            XCTAssertGreaterThan(pid, 0)
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            // Measurement starts here. No terminate/launch/open-book fallback is permitted.
            settings.activate()
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 10))
            let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.state == .runningBackground || app.state == .runningBackgroundSuspended
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 10), .completed,
                           "Another real App must be foreground while the reader process is backgrounded")
            XCTAssertTrue(app.state == .runningBackground || app.state == .runningBackgroundSuspended)
            let returnDeadline = Date().addingTimeInterval(10)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: max(0, returnDeadline.timeIntervalSinceNow)))
            waitForExclusiveReaderForeground(app, previousApp: settings, deadline: returnDeadline)
            XCTAssertNotEqual(settings.state, .runningForeground)
            XCTAssertEqual(sceneRoundTripPID(app), pid, "A terminated/relaunched process is not recovery")
            XCTAssertTrue(viewport(app).exists, "Returning to the shelf or losing the reader must fail")
            XCTAssertEqual(visibleCanvases(app), before, "The same stationary synthetic reader must remain visible")
            XCTAssertFalse(app.buttons["reader.tools.settings"].isHittable)
            // No scroll, AX action, showTools helper, context helper or second tap before this assertion.
            viewport(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let exit = app.buttons["reader.exit"], dock = app.buttons["reader.tools.settings"]
            let recalled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                exit.exists && exit.isHittable && dock.exists && dock.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [recalled], timeout: 10), .completed,
                           "One fresh stationary central native tap must restore both header and dock")
            XCTAssertTrue(exit.exists && exit.isHittable && dock.exists && dock.isHittable)
            openSettings(app)
            app.buttons["reader.font.increase"].tap()
            XCTAssertTrue(app.staticTexts["reader.font.value"].label.contains("21"))
            closePanel(app)
            openDirectory(app)
            scrollTo(app.buttons["下一组"], in: app.tables.firstMatch)
            app.buttons["下一组"].tap()
            let distant = app.buttons["reader.chapter.32"]
            waitHittable(distant); distant.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_33", app).waitForExistence(timeout: 10),
                          "A real distant body-window update must complete, not just re-enable the gesture")
            XCTAssertFalse(endMarker("UI_CHAPTER_1", app).exists)
            XCTAssertEqual(sceneRoundTripPID(app), pid)
        }
    }

    @MainActor func testBookmarksPersistIsolateAndJumpAfterRelaunch() {
        withFixture { app in
            open("UITest-Long-A", app); openDirectory(app)
            let section = app.buttons["reader.contents.bookmarks"]
            waitHittable(section); section.tap()
            let add = app.buttons["reader.bookmarks.add"]
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                add.exists && add.isHittable && add.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
            add.tap()
            let addEditor = app.alerts["添加书签"]
            waitHittable(addEditor.buttons["取消"]); addEditor.buttons["取消"].tap()
            XCTAssertEqual(app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",
                "reader.bookmark.", "reader.bookmark.delete.")).count, 0)
            waitHittable(add); add.tap()
            saveBookmarkNameEditor("添加书签", name: "创建时名称", app)
            let rows = app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",
                "reader.bookmark.", "reader.bookmark.delete."))
            waitHittable(rows.firstMatch)
            let identifier = rows.firstMatch.identifier
            XCTAssertTrue(rows.firstMatch.label.contains("创建时名称"))
            XCTAssertEqual(rows.count, 1)
            XCTAssertFalse(add.isEnabled)
            renameBookmark(identifier, to: "第一章起点", app)
            closePanel(app); openDirectory(app)
            scrollTo(app.buttons["下一组"], in: app.tables.firstMatch)
            app.buttons["下一组"].tap()
            let chapter = app.buttons["reader.chapter.32"]
            waitHittable(chapter); chapter.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_33", app).waitForExistence(timeout: 10))
            showTools(app); exitReader(app)
            open("UITest-Short-B", app); openDirectory(app)
            waitHittable(section); section.tap()
            XCTAssertTrue(app.staticTexts["reader.bookmarks.empty"].waitForExistence(timeout: 10))
            XCTAssertEqual(rows.count, 0)
            closePanel(app); exitReader(app)
            Self.captureEvidence(app, testName: name, stage: "bookmarks-before-relaunch")
            app.terminate(); app.launch() // Same synthetic database and fixture UUID.
            open("UITest-Long-A", app); openDirectory(app)
            waitHittable(section); section.tap()
            let saved = app.buttons[identifier]
            waitHittable(saved)
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(saved.label.contains("第一章起点"))
            saved.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_1", app).waitForExistence(timeout: 10))
            XCTAssertFalse(endMarker("UI_CHAPTER_33", app).exists)
            showTools(app); openDirectory(app)
            waitHittable(section); section.tap()
            waitHittable(app.buttons[identifier])
            XCTAssertFalse(add.isEnabled)
            Self.captureEvidence(app, testName: name, stage: "bookmarks-restored")
            closePanel(app)
        }
    }

    @MainActor func testNearbyBookmarksKeepIndependentNamesAndExactJumps() {
        // Independent fixture: no bookmark, position or process state is inherited from another case.
        withFixture { app in
            open("UITest-Long-A", app); openDirectory(app)
            let section = app.buttons["reader.contents.bookmarks"]
            waitHittable(section); section.tap()
            let add = app.buttons["reader.bookmarks.add"]
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                add.exists && add.isHittable && add.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
            add.tap()
            saveBookmarkNameEditor("添加书签", name: "第一章起点", app)
            let rows = app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",
                "reader.bookmark.", "reader.bookmark.delete."))
            waitHittable(rows.firstMatch)
            let identifier = rows.firstMatch.identifier
            let saved = app.buttons[identifier]
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(saved.label.contains("第一章起点"))
            XCTAssertFalse(add.isEnabled)
            Self.captureEvidence(app, testName: name, stage: "bookmarks-nearby-initial")
            closePanel(app)
            let beforeNearby = visibleCanvases(app)
            let start = viewport(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            let end = start.withOffset(CGVector(dx: 0, dy: -80))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertNotEqual(visibleCanvases(app), beforeNearby)
            showTools(app)
            let nearbyCanvas = visibleCanvases(app).first
            XCTAssertNotNil(nearbyCanvas)
            guard let nearbyCanvas, let initialCanvas = beforeNearby.first else { return }
            XCTAssertEqual(nearbyCanvas.label, initialCanvas.label)
            XCTAssertGreaterThan(initialCanvas.frame.minY - nearbyCanvas.frame.minY, 44)
            openDirectory(app); waitHittable(section); section.tap()
            let nearbyReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                add.exists && add.isHittable && add.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [nearbyReady], timeout: 10), .completed)
            add.tap()
            saveBookmarkNameEditor("添加书签", name: "", app)
            let twoRows = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in rows.count == 2 }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [twoRows], timeout: 10), .completed)
            let nearby = rows.allElementsBoundByIndex.first { $0.identifier != identifier }
            XCTAssertNotNil(nearby)
            guard let nearby else { return }
            XCTAssertTrue(nearby.label.contains("UI_CHAPTER_1"), "The second bookmark must still belong to chapter 1")
            let nearbyID = nearby.identifier
            renameBookmark(nearbyID, to: "第一章附近", app)
            scrollTo(saved, in: bookmarkList(app)); saved.tap()
            XCTAssertTrue(endMarker("UI_CHAPTER_1", app).waitForExistence(timeout: 10))
            let firstReturned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let canvas = self.visibleCanvases(app).first else { return false }
                return canvas.label == initialCanvas.label && abs(canvas.frame.minY - initialCanvas.frame.minY) < 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [firstReturned], timeout: 10), .completed)
            showTools(app); openDirectory(app); waitHittable(section); section.tap()
            let secondSaved = app.buttons[nearbyID]
            scrollTo(secondSaved, in: bookmarkList(app)); secondSaved.tap()
            XCTAssertTrue(viewport(app).waitForExistence(timeout: 10))
            // Default 20pt font + 7pt spacing: allow at most one line for lineFraction=0 normalization.
            // Staying at bookmark one cannot pass: the saved displacement above exceeds this bound.
            let secondReturned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let canvas = self.visibleCanvases(app).first else { return false }
                return canvas.label == nearbyCanvas.label &&
                    abs(canvas.frame.minY - nearbyCanvas.frame.minY) <= 44 &&
                    initialCanvas.frame.minY - canvas.frame.minY > 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [secondReturned], timeout: 10), .completed)
            XCTAssertFalse(app.staticTexts["reader.bookmarks.error"].exists)
            showTools(app); openDirectory(app); waitHittable(section); section.tap()
            XCTAssertEqual(rows.count, 2)
            XCTAssertTrue(app.buttons[nearbyID].label.contains("第一章附近"))
            closePanel(app)
        }
    }

    // Use a fresh library with one saved record. This path needs neither the name
    // editor nor the jump button to work before it can test the confirmation dialog.
    @MainActor func testExistingBookmarkCancellationAndConfirmedDeletion() {
        withFixture(v1Fixture: "savedBookmark") { app in
            let identifier = XCTContext.runActivity(named: "前置 · 打开预存短文书签") { _ in
                open("UITest-Short-B", app)
                openBookmarkPanel(app)
                return namedBookmark("预存短文", app)
            }
            checkBookmarkDeletion(identifier, named: "预存短文", app)
            closePanel(app); exitReader(app, shelfBook: "UITest-Short-B")
            XCTContext.runActivity(named: "重启 · 原数据库中确认删除的书签不再出现") { _ in
                app.terminate()
                app.launchEnvironment["YUEJING_UI_TEST_REOPEN"] = "1"
                app.launch()
                open("UITest-Short-B", app)
                openBookmarkPanel(app)
                XCTAssertTrue(app.staticTexts["reader.bookmarks.empty"].waitForExistence(timeout: 10))
                XCTAssertEqual(bookmarkRows(app).count, 0)
                XCTAssertFalse(app.buttons[identifier].exists)
            }
            closePanel(app); exitReader(app, shelfBook: "UITest-Short-B")
        }
    }

    @MainActor func testBookmarksAccessibilityCloseAndConfirmedDeletion() {
        withFixture(largeText: true) { app in
            XCTContext.runActivity(named: "前置 · 大字书架找到短文并进入正文") { _ in
                let probe = app.staticTexts["ui.fixture.shelf.scheme"]
                XCTAssertTrue(probe.waitForExistence(timeout: 15))
                XCTAssertTrue((probe.value as? String)?.contains("accessibility") == true)
                open("UITest-Short-B", app)
            }
            XCTContext.runActivity(named: "前置 · 从目录打开书签") { _ in
                openBookmarkPanel(app)
            }
            let identifier = XCTContext.runActivity(named: "创建 · 新书签显示输入的名称") { _ in
                let add = app.buttons["reader.bookmarks.add"]
                let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    add.exists && add.isHittable && add.isEnabled
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
                add.tap()
                saveBookmarkNameEditor("添加书签", name: "创建时短文", app)
                return namedBookmark("创建时短文", app)
            }
            XCTContext.runActivity(named: "重命名 · 关闭后重开仍是同一条书签") { _ in
                renameBookmark(identifier, to: "短文标记", app)
                waitHittable(app.buttons["reader.panel.close"]); closePanel(app)
                openBookmarkPanel(app)
                XCTAssertEqual(namedBookmark("短文标记", app), identifier)
            }
            XCTContext.runActivity(named: "跳转 · 返回短文正文并找到原书签") { _ in
                let saved = app.buttons[identifier]
                scrollTo(saved, in: bookmarkList(app)); saved.tap()
                XCTAssertTrue(endMarker("UI-END-B", app).waitForExistence(timeout: 10))
                let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    !app.buttons["reader.panel.close"].exists
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
                showTools(app); openBookmarkPanel(app)
            }
            checkBookmarkDeletion(identifier, named: "短文标记", app)
            Self.captureEvidence(app, testName: name, stage: "bookmarks-accessibility-deleted")
            closePanel(app); exitReader(app, shelfBook: "UITest-Short-B")
        }
    }

    @MainActor private func openBookmarkPanel(_ app: XCUIApplication) {
        openDirectory(app)
        let section = app.buttons["reader.contents.bookmarks"]
        waitHittable(section); section.tap()
    }

    @MainActor private func bookmarkRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)",
            "reader.bookmark.", "reader.bookmark.delete."))
    }

    @MainActor private func namedBookmark(_ expected: String, _ app: XCUIApplication) -> String {
        let rows = bookmarkRows(app)
        let saved = rows.firstMatch
        let lists = app.descendants(matching: .any).matching(identifier: "reader.bookmarks.list")
        revealForTap(saved, in: lists.firstMatch)
        XCTAssertEqual(lists.count, 1)
        XCTAssertTrue(saved.exists)
        XCTAssertTrue(saved.label.contains(expected))
        XCTAssertEqual(rows.count, 1)
        return saved.identifier
    }

    @MainActor private func checkBookmarkDeletion(_ identifier: String, named expected: String, _ app: XCUIApplication) {
        let saved = app.buttons[identifier]
        let id = String(identifier.dropFirst("reader.bookmark.".count))
        let delete = app.buttons["reader.bookmark.delete." + id]
        let confirm = app.buttons["reader.bookmarks.confirmDelete"]
        XCTContext.runActivity(named: "取消删除 · 原书签及名称保留") { _ in
            revealForTap(delete, in: bookmarkList(app)); delete.tap()
            let cancel = app.buttons["取消"]
            waitHittable(cancel)
            XCTAssertTrue(confirm.exists)
            cancel.tap()
            waitHittable(delete)
            XCTAssertFalse(confirm.exists)
            revealForTap(saved, in: bookmarkList(app))
            XCTAssertTrue(saved.exists)
            XCTAssertTrue(saved.label.contains(expected))
        }
        XCTContext.runActivity(named: "确认删除 · 原条目消失，列表为空") { _ in
            revealForTap(delete, in: bookmarkList(app)); delete.tap()
            waitHittable(confirm); confirm.tap()
            XCTAssertTrue(app.staticTexts["reader.bookmarks.empty"].waitForExistence(timeout: 10))
            XCTAssertEqual(bookmarkRows(app).count, 0)
            XCTAssertFalse(saved.exists)
        }
    }

    // A lazy shelf or bookmark row may first materialize during scrolling.
    // A gesture, lookup and the final hit test all use the same deadline.
    @MainActor private func revealForTap(_ element: XCUIElement, in scroll: XCUIElement,
                                         timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        if element.exists && element.isHittable { return }
        let canScroll = scroll.exists || scroll.waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow))
        // A swipe waits for the app to settle and may finish after the
        // deadline. Always inspect its result before deciding to stop.
        while true {
            let present = element.exists
            if present && element.isHittable { return }
            guard canScroll && Date() < deadline else { break }
            if present && element.frame.midY < scroll.frame.midY {
                scroll.swipeDown(velocity: .slow)
            } else {
                scroll.swipeUp(velocity: .slow)
            }
        }
        XCTFail("滚动后目标控件未出现或无法点击", file: file, line: line)
    }

    @MainActor private func renameBookmark(_ identifier: String, to name: String, _ app: XCUIApplication) {
        let id = String(identifier.dropFirst("reader.bookmark.".count))
        let rename = app.buttons["reader.bookmarks.rename." + id]
        scrollTo(rename, in: bookmarkList(app)); rename.tap()
        saveBookmarkNameEditor("重命名书签", name: name, app)
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons[identifier].exists && app.buttons[identifier].label.contains(name)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
    }

    @MainActor private func bookmarkList(_ app: XCUIApplication) -> XCUIElement {
        // SwiftUI List is a CollectionView on the observed native runtime, not a Table.
        let matches = app.descendants(matching: .any).matching(identifier: "reader.bookmarks.list")
        XCTAssertEqual(matches.count, 1)
        return matches.firstMatch
    }
    @MainActor private func saveBookmarkNameEditor(_ title: String, name: String, _ app: XCUIApplication) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertEqual(alert.textFields.count, 1)
        let field = alert.textFields.firstMatch
        waitHittable(field)
        XCTAssertEqual(field.placeholderValue, "书签名称")
        field.tap()
        let existing = field.value as? String ?? ""
        if !existing.isEmpty && existing != "书签名称" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        if !name.isEmpty { field.typeText(name) }
        let save = alert.buttons["保存"]
        waitHittable(save); XCTAssertTrue(save.isEnabled); save.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !alert.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
    }

    @MainActor private func sceneRoundTripPID(_ app: XCUIApplication) -> Int {
        // Public debugDescription, not an invented XCUIApplication.processID property or KVC.
        // The textual format is not guaranteed: absence is a failure, never a skip/relaunch.
        let description = app.debugDescription
        let expression = try? NSRegularExpression(pattern: #"\bApplication\b[^\n]*\bpid:\s*(\d+)"#)
        guard let match = expression?.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)),
              let range = Range(match.range(at: 1), in: description), let pid = Int(description[range]), pid > 0 else {
            XCTFail("Public application description did not expose a process identity"); return 0
        }
        return pid
    }

    @MainActor private func assertNoReaderAbout(_ app: XCUIApplication) {
        for id in ["reader.info.license", "library.about.license", "app.version", "epub.settings.scopeNote"] {
            XCTAssertFalse(app.descendants(matching: .any)[id].exists, id)
        }
        for title in ["开源许可", "维护信息", "兼容与范围"] { XCTAssertFalse(app.staticTexts[title].exists, title) }
    }

    @MainActor func testAutoReadingToolbarStartsChangesPaceAndPauses() {
        withFixture { app in
            open("UITest-Long-A", app)
            let play = app.buttons["reader.autoRead.play"], pace = app.buttons["reader.autoRead.pace"]
            waitHittable(play); XCTAssertEqual(play.label, "自动阅读")
            XCTAssertFalse(app.buttons["reader.speech.start"].exists)
            XCTAssertFalse(app.buttons["听书"].exists)
            waitHittable(pace)
            guard let original = pace.value as? String, !original.isEmpty else {
                XCTFail("The current pace must be exposed before starting")
                return
            }
            play.tap(); waitHittable(play); XCTAssertEqual(play.label, "暂停自动阅读")
            waitHittable(pace); pace.tap()
            let name = original == "快速" ? "适中" : "快速"
            selectPace(name, control: pace, in: app)
            XCTAssertEqual(pace.value as? String, name)
            XCTAssertEqual(play.label, "暂停自动阅读")
            play.tap(); waitHittable(play); XCTAssertEqual(play.label, "自动阅读")
            // Verify a single tap on the restored toolbar. Changing pace while
            // stopped must not restart playback or lose the previous choice.
            waitHittable(app.buttons["reader.tools.settings"])
            let pausedPace = app.buttons["reader.autoRead.pace"]
            waitHittable(pausedPace)
            XCTAssertTrue(pausedPace.isEnabled)
            XCTAssertEqual(pausedPace.value as? String, name)
            pausedPace.tap()
            selectPace(original, control: pausedPace, in: app)
            XCTAssertEqual(pace.value as? String, original)
            XCTAssertEqual(play.label, "自动阅读")
            exitReader(app)
        }
    }

    @MainActor private func selectPace(_ title: String, control: XCUIElement, in app: XCUIApplication) {
        // The option label becomes the toolbar's value while the sheet dismisses.
        // Share the original option deadline across discovery, one tap and the result.
        let deadline = Date().addingTimeInterval(10)
        let option = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        waitHittable(option, timeout: max(0, deadline.timeIntervalSinceNow))
        option.tap()
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !option.exists && control.exists && control.isHittable && control.isEnabled && (control.value as? String) == title
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: max(0, deadline.timeIntervalSinceNow)), .completed,
                       "单次选速后应关闭选项并显示所选速度 \(title)")
    }

    @MainActor private func openDeveloperSwitch(_ app: XCUIApplication) -> XCUIElement {
        let settings = app.buttons["library.tab.settings"]
        waitHittable(settings); settings.tap()
        let mode = app.switches["library.developerMode"]
        revealSetting(mode, app, in: app.scrollViews.firstMatch)
        return mode
    }

    @MainActor private func checkShelfAbout(_ app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.staticTexts["关于阅境"].exists)
        let version = scroll.descendants(matching: .any)["app.version"]
        revealSetting(version, app, in: scroll)
        XCTAssertTrue(version.label.contains("构建"))
        XCTAssertFalse(version.label.contains("未知"))
        // Developer mode must not gate the library license page. Its optional
        // component detail has a separate test, independent of the reader.
        openShelfLicense(app)
        returnFromShelfLicense(app)
    }

    @MainActor private func openShelfLicense(_ app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        let license = scroll.buttons["library.about.license"]
        revealForTap(license, in: scroll)
        license.tap()
        waitHittable(app.navigationBars["开源许可"].buttons.firstMatch)
    }

    @MainActor private func returnFromShelfLicense(_ app: XCUIApplication) {
        let back = app.navigationBars["开源许可"].buttons.firstMatch
        waitHittable(back)
        back.tap()
        waitHittable(app.buttons["library.tab.settings"])
    }

    @MainActor private func revealSetting(_ element: XCUIElement, _ app: XCUIApplication, in container: XCUIElement? = nil) {
        let scroll = container ?? app.scrollViews["reader.settings.scroll"]
        for _ in 0..<12 {
            if element.isHittable { break }
            if element.exists && element.frame.midY < scroll.frame.midY {
                scroll.swipeDown(velocity: .slow)
            } else {
                scroll.swipeUp(velocity: .slow)
            }
        }
        waitHittable(element)
    }

    @MainActor private func withFixture(largeText: Bool = false, v1Fixture: String? = nil, readingPair: Bool = false, testName: String = #function,
                                      _ run: (XCUIApplication) -> Void) {
        let orientation = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let session = UUID().uuidString
        app.launchEnvironment["YUEJING_UI_TEST_SESSION"] = session
        if let v1Fixture { app.launchEnvironment["YUEJING_UI_TEST_V1"] = v1Fixture }
        if readingPair {
            app.launchEnvironment["YUEJING_UI_TEST_TURN_PAIR"] = "1"
            app.launchArguments += ["-story.showThinkingChain", "YES", "-story.xiaobaix.blockRender.enabled", "YES",
                                    "-story.image.autoGenerateEnabled", "NO", "-story.image.autoFirstPortraitEnabled", "NO"]
        }
        if v1Fixture == "openingDirector" {
            // The temporary session UUID cannot be an existing profile. A failed
            // lookup must stop before the scheduler, even with follow-chat enabled.
            app.launchArguments += ["-story.illustration.mode", "directorAPI",
                                    "-story.feature.model.illustrationDirector", session,
                                    "-story.illustration.directorFollowChat", "YES",
                                    "-story.illustration.auto", "YES", "-story.image.autoGenerateEnabled", "YES",
                                    "-story.image.autoFirstPortraitEnabled", "NO"]
        }
        if v1Fixture == "imageEvidence" {
            app.launchArguments += ["-story.illustration.mode", "directImage", "-story.illustration.directScope", "scene",
                                    "-story.illustration.count", "1", "-story.image.autoGenerateEnabled", "NO"]
        }
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        let key = Self.evidenceCase(testName)
        ReadingEntryEvidence.prepare(app, key: key, session: session)
        Self.finalEvidenceCases.remove(key)
        Self.pendingExitEvidenceCases.remove(key)
        Self.hitProbeSessions.removeValue(forKey: key)
        Self.hitProbeSequences.removeValue(forKey: key)
        Self.hitProbeRoutes.removeValue(forKey: key)
        Self.hitProbeWindows.removeValue(forKey: key)
        Self.hitProbePIDs.removeValue(forKey: key)
        if key == "testSettingsCloseThenScrollExitAndReopenSameAndOtherBook" {
            app.launchEnvironment["YUEJING_READER_HIT_PROBE"] = "1"
            Self.hitProbeSessions[key] = session
        }
        defer {
            // Always collect while this App is alive, before either termination path.
            Self.captureEvidence(app, testName: key, stage: "before-terminate",
                includeExitReadiness: Self.pendingExitEvidenceCases.contains(key))
            Self.finalEvidenceCases.insert(key)
            Self.pendingExitEvidenceCases.remove(key)
            app.terminate(); XCUIDevice.shared.orientation = orientation
        }
        app.launch(); run(app)
    }
    @MainActor private func open(_ title: String, _ app: XCUIApplication) {
        let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        let shelf = app.scrollViews.containing(.textField, identifier: "library.shelf.search").firstMatch
        revealForTap(book, in: shelf, timeout: 20)
        book.tap()
        // Content and tools share the original 20-second post-tap budget.
        let deadline = Date().addingTimeInterval(20)
        let marker = title == "UITest-Long-A" ? "UI_A_C" : "UI-END-B"
        let table = viewport(app)
        let visibleBook = NSPredicate { _, _ in
            guard table.exists, table.isHittable else { return false }
            let bounds = table.frame.intersection(app.windows.firstMatch.frame)
            guard !bounds.isNull, bounds.width >= 100, bounds.height >= 100 else { return false }
            return table.cells.allElementsBoundByIndex.contains { cell in
                let canvas = cell.staticTexts["reader.text.canvas"]
                guard canvas.exists, canvas.label.contains(marker) else { return false }
                let visible = canvas.frame.intersection(bounds)
                return !visible.isNull && visible.width >= 100 && visible.height >= 44
            }
        }
        let ready = XCTNSPredicateExpectation(predicate: visibleBook, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: max(0.01, deadline.timeIntervalSinceNow)), .completed,
                       "The expected synthetic book must have content geometrically visible in the reader viewport")
        let key = Self.evidenceCase(name)
        revealDockControl("reader.tools.settings", app, deadline: deadline)
        let entryDiagnostic = ReadingEntryEvidence.beforeSettings(app, key: key, sharedDeadline: deadline)
        waitHittable(app.buttons["reader.tools.settings"], timeout: max(0.01, deadline.timeIntervalSinceNow), onFailure: {
            if entryDiagnostic { ReadingEntryEvidence.settingsFailed(app, key: key) }
        })
        Self.captureEvidence(app, testName: name, stage: "open", expectedBook: title)
    }

    private static func evidenceCase(_ value: String) -> String {
        value.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
            .last(where: { $0.hasPrefix("test") }).map(String.init) ?? "unknown-case"
    }

    @MainActor private static func captureEvidence(_ app: XCUIApplication, testName: String, stage: String,
                                                   expectedBook: String? = nil, includeExitReadiness: Bool = false,
                                                   probeDeadline: Date? = nil) {
        let key = evidenceCase(testName)
        let evidenceStartedUptime = ProcessInfo.processInfo.systemUptime
        let probeBudgetAtStart = probeDeadline.map { String($0.timeIntervalSinceNow) } ?? "not-applicable"
        let stateSampledAt = Date().timeIntervalSince1970
        let state = app.state
        let screenshotStartedAt = Date().timeIntervalSince1970
        let screenshot = state == .runningForeground ? app.screenshot() : XCUIScreen.main.screenshot()
        let screenshotEndedAt = Date().timeIntervalSince1970
        let prefix = "YueJingUI--\(key)--\(stage)"
        let image = XCTAttachment(data: screenshot.pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = prefix + ".png"; image.lifetime = .keepAlways
        XCTContext.runActivity(named: prefix) { activity in activity.add(image) }
        // Persist the PNG before any subsequent AX query can fail or time out.
        if includeExitReadiness, hitProbeSessions[key] != nil, state == .runningForeground {
            captureHitProbe(app, key: key, prefix: prefix, deadline: probeDeadline)
        }
        // In the timed path we already have the screenshot, app hit probe,
        // hierarchy and live control checks. Reserve the extra sequential
        // accessibility queries for failures outside the interaction budget.
        if includeExitReadiness, probeDeadline == nil, state != .notRunning, state != .unknown {
            // Each query has its own interval. These observations are not an atomic snapshot.
            @MainActor func sample(_ label: String, _ read: @MainActor () -> String) -> String {
                let startedAt = Date().timeIntervalSince1970
                let value = read()
                return "\(label): startedAtUnix=\(startedAt), endedAtUnix=\(Date().timeIntervalSince1970), value=\(value)\n"
            }
            let exit = app.buttons["reader.exit"], settings = app.buttons["reader.tools.settings"]
            let viewport = app.tables["reader.viewport"], window = app.windows.firstMatch
            var observations = "Sequential observations after the PNG; not atomic or proof of the tap-time state.\n"
            observations += sample("reader.exit.exists") { String(exit.exists) }
            observations += sample("reader.exit.isHittable") { String(exit.isHittable) }
            observations += sample("reader.exit.frame") { exit.exists ? String(describing: exit.frame) : "unavailable: not found during this query" }
            observations += sample("reader.tools.settings.exists") { String(settings.exists) }
            observations += sample("reader.tools.settings.isHittable") { String(settings.isHittable) }
            observations += sample("reader.tools.settings.frame") { settings.exists ? String(describing: settings.frame) : "unavailable: not found during this query" }
            observations += sample("reader.viewport.frame") { viewport.exists ? String(describing: viewport.frame) : "unavailable: not found during this query" }
            observations += sample("window.frame") { window.exists ? String(describing: window.frame) : "unavailable: not found during this query" }
            let properties = XCTAttachment(data: Data(observations.utf8), uniformTypeIdentifier: "public.utf8-plain-text")
            properties.name = prefix + ".readiness.txt"; properties.lifetime = .keepAlways
            XCTContext.runActivity(named: prefix + "--readiness") { activity in activity.add(properties) }
        }
        let axStartedAt = Date().timeIntervalSince1970
        let description = state == .notRunning || state == .unknown
            ? "App is not running; a full App AX hierarchy is unavailable."
            : app.debugDescription
        let axEndedAt = Date().timeIntervalSince1970
        let probeBudgetAtEnd = probeDeadline.map { String($0.timeIntervalSinceNow) } ?? "not-applicable"
        let evidenceDuration = ProcessInfo.processInfo.systemUptime - evidenceStartedUptime
        let descriptionText = "YueJing UI evidence\ncase: \(key)\nstage: \(stage)\nappState: \(state.rawValue)\nexpectedBook: \(expectedBook ?? "not specified")\nstateSampledAtUnix: \(stateSampledAt)\nscreenshotStartedAtUnix: \(screenshotStartedAt)\nscreenshotEndedAtUnix: \(screenshotEndedAt)\naxStartedAtUnix: \(axStartedAt)\naxEndedAtUnix: \(axEndedAt)\nprobeBudgetAtStartSeconds: \(probeBudgetAtStart)\nprobeBudgetAtEndSeconds: \(probeBudgetAtEnd)\nevidenceDurationSeconds: \(evidenceDuration)\nobservationsAreSequential: true\nfullAppDebugDescription:\n\(description)"
        let text = XCTAttachment(data: Data(descriptionText.utf8), uniformTypeIdentifier: "public.utf8-plain-text")
        text.name = prefix + ".ax.txt"; text.lifetime = .keepAlways
        XCTContext.runActivity(named: prefix + "--ax") { activity in activity.add(text) }
    }
    @MainActor private static func captureHitProbe(_ app: XCUIApplication, key: String, prefix: String, deadline: Date?) {
        var record: [String: Any] = ["validation": "unknown", "sequentialNotAtomic": true,
            "runnerPID": ProcessInfo.processInfo.processIdentifier, "queryStartedUptime": ProcessInfo.processInfo.systemUptime,
            "insideSharedFunctionalBudget": deadline != nil, "observationMayChangeTiming": true]
        if let deadline { record["budgetRemainingAtStartSeconds"] = deadline.timeIntervalSinceNow }
        var reasons: [String] = []
        @MainActor func rectangle(_ element: XCUIElement) -> CGRect? { element.exists ? element.frame : nil }
        if let deadline, deadline.timeIntervalSinceNow <= 0 { reasons.append("shared-budget-expired-no-probe-read") }
        else {
            let frameStarted = ProcessInfo.processInfo.systemUptime
            let exitRect = rectangle(app.buttons["reader.exit"]), settingsRect = rectangle(app.buttons["reader.tools.settings"])
            record["frameQueryStartedUptime"] = frameStarted
            record["frameQueryEndedUptime"] = ProcessInfo.processInfo.systemUptime
            if let rect = exitRect { record["testExitFrame"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)] }
            if let rect = settingsRect { record["testSettingsFrame"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)] }
            let started = ProcessInfo.processInfo.systemUptime
            let endpoint = app.descendants(matching: .any).matching(identifier: "ui.fixture.reader.hitprobe").firstMatch
            if let deadline, deadline.timeIntervalSinceNow <= 0 { reasons.append("shared-budget-expired-before-value") }
            else if endpoint.exists, let raw = endpoint.value as? String, raw.utf8.count <= 65536,
                    let payload = raw.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: payload),
                    let value = object as? [String: Any] {
                let ended = ProcessInfo.processInfo.systemUptime
                record["valueQueryStartedUptime"] = started; record["valueQueryEndedUptime"] = ended
                record["appSample"] = value
                if value["schema"] as? Int != 1 { reasons.append("unsupported-probe-schema") }
                if value["nonce"] as? String != hitProbeSessions[key] || value["bundle"] as? String != "dev.yuejing.app" {
                    reasons.append("process-or-fixture-identity-mismatch")
                }
                if let pid = value["appPID"] as? Int, pid > 0, pid != Int(ProcessInfo.processInfo.processIdentifier) {
                    if let expected = hitProbePIDs[key], expected != pid { reasons.append("app-process-changed") }
                    if reasons.isEmpty { hitProbePIDs[key] = pid }
                } else { reasons.append("missing-or-runner-process") }
                if let from = value["startedUptime"] as? Double, let to = value["endedUptime"] as? Double {
                    record["ageAtReadSeconds"] = ended - to
                    if from < started || to > ended || to < from { reasons.append("cached-or-clock-mismatched-value") }
                } else { reasons.append("missing-sample-time") }
                if let sequence = value["sequence"] as? Int {
                    if sequence <= (hitProbeSequences[key] ?? 0) { reasons.append("non-increasing-sequence") }
                    hitProbeSequences[key] = max(sequence, hitProbeSequences[key] ?? 0)
                } else { reasons.append("missing-sequence") }
                if let route = value["routeID"] as? String, let window = value["windowToken"] as? String {
                    if let expected = hitProbeRoutes[key], expected != route { reasons.append("route-mismatch") }
                    if let expected = hitProbeWindows[key], expected != window { reasons.append("window-mismatch") }
                    if reasons.isEmpty { hitProbeRoutes[key] = route; hitProbeWindows[key] = window }
                } else { reasons.append("missing-route-or-window") }
                @MainActor func matches(_ raw: Any?, _ expected: CGRect?) -> Bool {
                    guard let actual = raw as? [Double], actual.count == 4, let expected else { return false }
                    return zip(actual, [Double(expected.minX), Double(expected.minY), Double(expected.width), Double(expected.height)])
                        .allSatisfy { $0.0.isFinite && abs($0.0 - $0.1) <= 0.5 }
                }
                if !matches(value["exitScreenRect"], exitRect) { reasons.append("marker-and-AX-geometry-unconfirmed") }
                let hit = value["hit"] as? [String: Any]
                record["bottomGeometryValidation"] = matches(hit?["bottomScreenRect"], settingsRect)
                    ? "matched-sequentially-not-atomic" : "unknown-unavailable-or-mismatched"
                if value["status"] as? String != "observed" { reasons.append("app-reported-unknown") }
                if reasons.isEmpty { record["validation"] = "observed-within-read-interval-not-atomic" }
            } else { reasons.append("probe-unavailable-or-unreadable-no-retry") }
        }
        record["unknownReasons"] = reasons; record["queryEndedUptime"] = ProcessInfo.processInfo.systemUptime
        if let deadline { record["budgetRemainingAtEndSeconds"] = deadline.timeIntervalSinceNow }
        let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])) ?? Data("{\"validation\":\"unknown-encoding\"}".utf8)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.utf8-plain-text")
        attachment.name = prefix + ".hitprobe.json"; attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: prefix + "--hitprobe") { activity in activity.add(attachment) }
    }
    @MainActor private func waitForExclusiveReaderForeground(_ app: XCUIApplication,
                                                            previousApp: XCUIApplication, deadline: Date) {
        var consecutiveMatches = 0
        var observations: [String] = []
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let readerBefore = app.state
            let previous = previousApp.state
            let readerAfter = app.state
            observations.append("\(readerBefore.rawValue)/\(previous.rawValue)/\(readerAfter.rawValue)")
            if observations.count > 4 { observations.removeFirst() }
            let departed = previous == .runningBackground || previous == .runningBackgroundSuspended || previous == .notRunning
            let matches = readerBefore == .runningForeground && readerAfter == .runningForeground && departed
            consecutiveMatches = matches ? consecutiveMatches + 1 : 0
            return consecutiveMatches >= 2
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: max(0, deadline.timeIntervalSinceNow))
        print("UI_C_FOREGROUND_WAIT result=\(result.rawValue) samples=\(observations.joined(separator: ","))")
        XCTAssertEqual(result, .completed, "Reader foreground and previous-App departure must agree within the same return budget")
    }

    @MainActor private func revealDockControl(_ id: String, _ app: XCUIApplication, deadline: Date) {
        let button = app.buttons[id]
        let scroll = app.scrollViews.containing(.button, identifier: id).firstMatch
        var readyInBounds = false
        for _ in 0..<3 {
            guard deadline.timeIntervalSinceNow > 0 else { break }
            let screen = app.windows.firstMatch.frame
            let bounds = scroll.exists ? scroll.frame.intersection(screen) : screen
            let targetFrame = button.exists ? button.frame : .null
            if !targetFrame.isNull && button.isHittable && bounds.contains(CGPoint(x: targetFrame.midX, y: targetFrame.midY)) {
                readyInBounds = deadline.timeIntervalSinceNow > 0
                break
            }
            guard scroll.exists, !bounds.isNull, bounds.width > 0, bounds.height > 0 else { break }
            if !targetFrame.isNull && targetFrame.midY < bounds.midY {
                scroll.swipeDown(velocity: .slow)
            } else {
                scroll.swipeUp(velocity: .slow)
            }
        }
        // Reuse readiness proved in this deadline; a second predicate poll can outlive its remainder.
        if !readyInBounds { waitHittable(button, timeout: max(0, deadline.timeIntervalSinceNow)) }
        let screen = app.windows.firstMatch.frame
        let bounds = scroll.exists ? scroll.frame.intersection(screen) : screen
        let targetFrame = button.frame
        XCTAssertTrue(bounds.contains(CGPoint(x: targetFrame.midX, y: targetFrame.midY)),
                      "The real target center must be inside its visible dock viewport before tapping")
    }

    @MainActor private func viewport(_ app: XCUIApplication) -> XCUIElement { app.tables["reader.viewport"] }
    @MainActor private func openSettings(_ app: XCUIApplication, sharedDeadline: Date? = nil) {
        let deadline = sharedDeadline ?? Date().addingTimeInterval(10)
        let id = "reader.tools.settings"
        revealDockControl(id, app, deadline: deadline)
        app.buttons[id].tap() // revealDockControl already proves real-target readiness in this deadline.
        waitHittable(app.buttons["reader.panel.close"])
        let exit = app.buttons["reader.exit"]
        XCTAssertFalse(exit.exists && exit.isHittable)
    }
    @MainActor private func openDirectory(_ app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(10)
        let id = "reader.tools.directory"
        revealDockControl(id, app, deadline: deadline)
        app.buttons[id].tap() // No duplicate AX waiter after the same readiness proof.
        waitHittable(app.buttons["reader.panel.close"])
    }
    @MainActor private func closePanel(_ app: XCUIApplication) {
        app.buttons["reader.panel.close"].tap()
        revealDockControl("reader.tools.settings", app, deadline: Date().addingTimeInterval(10))
    }
    @MainActor private func exitCondition(_ predicate: NSPredicate, until deadline: Date) -> Bool {
        guard deadline.timeIntervalSinceNow > 0 else { return false }
        // Do not spend a polling interval waiting for an already reachable control.
        if predicate.evaluate(with: nil) { return Date() <= deadline }
        let pending = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        let result = XCTWaiter.wait(for: [pending], timeout: max(0, deadline.timeIntervalSinceNow))
        return result == .completed && Date() <= deadline
    }

    @MainActor private func exitReader(_ app: XCUIApplication, shelfBook title: String = "UITest-Long-A") {
        // Readiness and return-to-shelf share the original ten-second shelf-wait budget.
        let deadline = Date().addingTimeInterval(10)
        let key = Self.evidenceCase(name)
        Self.pendingExitEvidenceCases.insert(key)
        let trace = Self.hitProbeSessions[key] != nil
        if trace {
            Self.captureEvidence(app, testName: key, stage: "probe-after-show", includeExitReadiness: true, probeDeadline: deadline)
        }
        let exit = app.buttons["reader.exit"], settings = app.buttons["reader.tools.settings"]
        revealDockControl("reader.tools.settings", app, deadline: deadline)
        let ready = NSPredicate { _, _ in
            let start = ProcessInfo.processInfo.systemUptime
            let ok = exit.exists && exit.isHittable && settings.exists && settings.isHittable
            if trace { print("EXIT_QUERY controls \(start) \(ProcessInfo.processInfo.systemUptime) ready=\(ok)") }
            return ok
        }
        guard exitCondition(ready, until: deadline) else {
            Self.captureEvidence(app, testName: key, stage: "exit-not-hittable", includeExitReadiness: true)
            XCTFail("Both reading controls, including the exit target itself, must be hittable within the shared budget")
            return
        }
        if trace {
            Self.captureEvidence(app, testName: key, stage: "exit-hittable", includeExitReadiness: true, probeDeadline: deadline)
        }
        if trace { print("EXIT_TAP start \(ProcessInfo.processInfo.systemUptime)") }
        exit.tap()
        if trace { print("EXIT_TAP returned \(ProcessInfo.processInfo.systemUptime)") }
        let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        let returned = NSPredicate { _, _ in
            let start = ProcessInfo.processInfo.systemUptime
            let ok = book.exists && book.isHittable && book.isEnabled
            if trace { print("EXIT_QUERY shelf \(start) \(ProcessInfo.processInfo.systemUptime) ready=\(ok)") }
            return ok
        }
        guard exitCondition(returned, until: deadline) else {
            Self.captureEvidence(app, testName: key, stage: "exit-shelf-not-ready", expectedBook: title,
                                 includeExitReadiness: true)
            XCTFail("退出后未在原共享时限内找到可点击的目标书籍 \(title)")
            return
        }
        XCTAssertFalse(app.staticTexts["暂时无法显示正文"].exists)
        Self.pendingExitEvidenceCases.remove(key)
        Self.hitProbeSequences.removeValue(forKey: key)
        Self.hitProbeRoutes.removeValue(forKey: key)
        Self.hitProbeWindows.removeValue(forKey: key)
    }
    @MainActor private func hasVisibleDockControl(_ app: XCUIApplication) -> Bool {
        let screen = app.windows.firstMatch.frame
        guard !screen.isNull, screen.width > 0, screen.height > 0 else { return false }
        for identifier in ["reader.tools.directory", "reader.tools.settings"] {
            let button = app.buttons[identifier]
            guard button.exists, button.isHittable else { continue }
            let scroll = app.scrollViews.containing(.button, identifier: identifier).firstMatch
            let bounds = scroll.exists ? scroll.frame.intersection(screen) : screen
            let frame = button.frame
            if !frame.isNull, frame.width > 0, frame.height > 0,
               !bounds.isNull, bounds.width > 0, bounds.height > 0,
               bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) { return true }
        }
        return false
    }

    @MainActor private func showTools(_ app: XCUIApplication) {
        // Preserve the finite two-touch inertia protocol; sharing its original 10+10-second allowance.
        let deadline = Date().addingTimeInterval(20)
        if !self.hasVisibleDockControl(app) {
            viewport(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let firstTouch = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                self.hasVisibleDockControl(app)
            }, object: nil)
            let result = XCTWaiter.wait(for: [firstTouch], timeout: min(10, max(0, deadline.timeIntervalSinceNow)))
            if result != .completed {
                // Only the existing second fresh touch after a possible inertia-stop touch.
                viewport(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        revealDockControl("reader.tools.settings", app, deadline: deadline)
    }
    @MainActor private func endMarker(_ text: String, _ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "reader.text.canvas", text)).firstMatch
    }
    private struct CanvasSample: Equatable { let label: String; let frame: CGRect }
    @MainActor private func visibleCanvases(_ app: XCUIApplication) -> [CanvasSample] {
        let visible = viewport(app).frame
        var samples: [CanvasSample] = []
        // DerivedReadingLayoutEngine.slices uses 0..<7. Enumerate that entire bounded
        // window and filter by geometry; never truncate a possible visible EOF cell.
        for cell in viewport(app).cells.allElementsBoundByIndex {
            guard cell.exists else { continue }
            let frame = cell.frame, overlap = frame.intersection(visible)
            guard !overlap.isNull, overlap.width > 1, overlap.height > 1 else { continue }
            let canvas = cell.staticTexts["reader.text.canvas"]
            if canvas.exists { samples.append(CanvasSample(label: canvas.label, frame: frame)) }
        }
        return samples.sorted { $0.frame.minY < $1.frame.minY }
    }
    @MainActor private func scrollTo(_ element: XCUIElement, in scroll: XCUIElement) {
        for _ in 0..<12 { if element.isHittable { break }; scroll.swipeUp(velocity: .slow) }
        waitHittable(element)
    }
    @MainActor private func waitHittable(_ element: XCUIElement, timeout: TimeInterval = 10,
                                         file: StaticString = #filePath, line: UInt = #line,
                                         onFailure: (@MainActor () -> Void)? = nil) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isHittable
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: timeout)
        if result != .completed { onFailure?() }
        XCTAssertEqual(result, .completed, "目标控件未出现或无法点击", file: file, line: line)
    }
    private func assertSameFrame(_ actual: CGRect, _ expected: CGRect) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.5); XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.5)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.5); XCTAssertEqual(actual.height, expected.height, accuracy: 0.5)
    }
}
