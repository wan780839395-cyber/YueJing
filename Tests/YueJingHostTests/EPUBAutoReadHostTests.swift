import Foundation
import ReaderDomain
import Testing
import UIKit
import WebKit
@testable import YueJing

@MainActor
@Suite(.serialized)
struct EPUBAutoReadHostTests {
    @Test func epubAutoReadAdvancesAcrossResidentChaptersAndStopsAtBookEnd() async throws {
        for layout in EPUBLayoutMode.allCases {
            for mode in EPUBReadingMode.allCases {
                try await withBook { service, id in
                    try await withReader(service, id, mode, layout) { model, controller in
                        let owner = try #require(model.autoReadOwner)
                        let first = try #require(model.presentationToken)
                        try #require(controller.beginAutoRead(for: first))
                        let scroll = controller.webView.scrollView
                        var checkedHandoff = false
                        controller.onLocatorEvent = { payload in
                            model.handleLocatorEvent(payload)
                            if model.promotingVisibleChapter {
                                checkedHandoff = true
                                let frozen = scroll.contentOffset
                                #expect(model.autoReadStep(from: owner, distance: 1) == .waiting)
                                #expect(scroll.contentOffset == frozen)
                            }
                        }
                        let before = scroll.contentOffset
                        let firstStep = model.autoReadStep(from: owner, distance: mode == .paged ? 0 : 3)
                        if mode == .paged {
                            try #require(firstStep == .waiting)
                            try await requireOneLanding(model, owner: owner)
                            #expect(abs(scroll.contentOffset.x - before.x - scroll.bounds.width) < 1)
                        } else {
                            try #require(firstStep == .advanced)
                            #expect(abs(scroll.contentOffset.y - before.y - 3) < 1)
                        }
                        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                        var step = firstStep
                        while step != .stop && ContinuousClock.now < deadline {
                            // Let the real WebKit scroll observer and epoch handoff run.
                            try await Task.sleep(for: .milliseconds(120))
                            step = model.autoReadStep(from: owner, distance: mode == .paged ? 0 : 400)
                        }
                        try #require(step == .stop)
                        try await until { model.ready && model.currentPosition?.path == model.spine.last }
                        if mode == .paged {
                            #expect(abs(scroll.contentOffset.x + scroll.bounds.width - scroll.contentSize.width) < 1)
                        }
                        #expect(model.autoReadOwner == owner && model.presentationToken != first)
                        #expect(checkedHandoff)
                        #expect(controller.documentLoadCount == 1)
                        let end = scroll.contentOffset
                        #expect(model.autoReadStep(from: owner, distance: 1) == .stop)
                        #expect(scroll.contentOffset == end)
                        #expect(await model.close())
                    }
                }
            }
        }
    }

    @Test func epubAutoReadEdgeTouchPausesWithoutTurningAndReopensAtConfirmedAnchor() async throws {
        try await withBook { service, id in
            var confirmed: EPUBReadingPosition?
            var oldOwner: EPUBNavigationToken?
            try await withReader(service, id, .paged, .reader) { model, controller in
                let owner = try #require(model.autoReadOwner)
                oldOwner = owner
                let token = try #require(model.presentationToken)
                let scroll = controller.webView.scrollView
                let edge = CGPoint(x: scroll.bounds.width * 0.95, y: scroll.bounds.midY)
                // A manual edge hit-test that hasn't replied must not turn after start.
                controller.handleViewportTap(at: edge)
                try #require(controller.beginAutoRead(for: token))
                let startX = scroll.contentOffset.x
                try #require(model.autoReadStep(from: owner, distance: 0) == .waiting)
                try await requireOneLanding(model, owner: owner)
                try #require(abs(scroll.contentOffset.x - startX - scroll.bounds.width) < 1)
                let landedX = scroll.contentOffset.x
                let session = AutoReadSession()
                session.start(mode: .paged) { model.autoReadStep(from: owner, distance: $0) }
                try #require(model.autoReadStep(from: owner, distance: 0) == .waiting)
                if !UIAccessibility.isReduceMotionEnabled {
                    try await until { scroll.contentOffset.x > landedX + 1 && scroll.contentOffset.x < landedX + scroll.bounds.width - 1 }
                } else {
                    #expect(abs(scroll.contentOffset.x - landedX - scroll.bounds.width) < 1)
                }
                let shield = EPUBAutoReadPauseSurface.Surface(frame: controller.view.bounds)
                shield.pause = {
                    session.stop()
                    controller.cancelAutoPage()
                }
                controller.view.addSubview(shield)
                #expect(controller.view.hitTest(edge, with: nil) === shield)
                shield.touchesBegan([], with: nil)
                let pausedOffset = scroll.contentOffset
                if !UIAccessibility.isReduceMotionEnabled {
                    #expect(pausedOffset.x > landedX && pausedOffset.x < landedX + scroll.bounds.width)
                }
                shield.removeFromSuperview()
                #expect(!session.isRunning)
                try await until {
                    guard model.ready, let payload = model.webView.latestPayload,
                          payload.epoch == token.epoch, payload.kind == .scroll else { return false }
                    return abs(payload.scrollX - Double(pausedOffset.x)) < 1
                }
                await model.flush()
                #expect(scroll.contentOffset == pausedOffset)
                let sample = try #require(await controller.sampleVisibleNow())
                confirmed = try #require(model.currentPosition)
                #expect(confirmed?.path == sample.path && confirmed?.node == sample.node && confirmed?.utf16Offset == sample.utf16Offset)
                #expect(await model.close())
            }
            try await withReader(service, id, .paged, .reader) { model, controller in
                #expect(model.navigationRequest?.targetPosition == confirmed)
                #expect(model.currentPosition == confirmed)
                let old = try #require(oldOwner)
                let offset = controller.webView.scrollView.contentOffset
                #expect(model.autoReadStep(from: old, distance: 0) == .stop)
                #expect(controller.webView.scrollView.contentOffset == offset)
                #expect(await model.close())
            }
        }
    }

    @Test func epubAutoReadRejectsOldOwnerDuringAndAfterExplicitNavigation() async throws {
        for mode in EPUBReadingMode.allCases {
            try await withBook { service, id in
                try await withReader(service, id, mode, .original) { model, controller in
                    let owner = try #require(model.autoReadOwner)
                    let old = try #require(model.presentationToken)
                    let path = try #require(model.spine.last)
                    let scroll = controller.webView.scrollView
                    if mode == .paged {
                        try #require(controller.beginAutoRead(for: old))
                        try #require(model.autoReadStep(from: owner, distance: 0) == .waiting)
                    }
                    model.navigateExplicitly(path: path, fragment: nil, target: nil)
                    #expect(model.autoReadStep(from: owner, distance: 4) == .stop)
                    try await until { model.ready && model.presentationToken?.path == path }
                    let offset = scroll.contentOffset
                    #expect(controller.autoReadStep(for: old, distance: 4) == .stop)
                    #expect(model.autoReadStep(from: owner, distance: 4) == .stop)
                    #expect(scroll.contentOffset == offset)
                    let current = try #require(model.autoReadOwner)
                    if mode == .paged {
                        try await until { controller.renderedChapterPaths.count == model.spine.count }
                        let token = try #require(model.presentationToken)
                        try #require(controller.beginAutoRead(for: token))
                        try #require(model.autoReadStep(from: current, distance: 0) == .waiting)
                    }
                    await model.suspend()
                    #expect(model.autoReadStep(from: current, distance: 4) == .stop)
                    if mode == .paged {
                        let sample = try #require(await controller.sampleVisibleNow())
                        let saved = try #require(model.currentPosition)
                        #expect(saved.path == sample.path && saved.node == sample.node && saved.utf16Offset == sample.utf16Offset)
                    }
                    await model.resume()
                    try await until { model.presentationToken != nil }
                    #expect(model.autoReadStep(from: current, distance: 4) == .stop)
                    let live = try #require(model.presentationToken)
                    model.handleLoadFailure(EPUBError.invalidPosition, token: live)
                    #expect(model.autoReadOwner == nil)
                    #expect(await model.close())
                }
            }
        }
    }

    @Test func epubManualTurnsKeepResidentDocumentAndVisibleLocatorInBothModes() async throws {
        for mode in EPUBReadingMode.allCases {
            try await withBook { service, id in
                try await withReader(service, id, mode, .reader) { model, controller in
                    let scroll = controller.webView.scrollView
                    let start = try await visibleLocator(model, controller)
                    let loads = controller.documentLoadCount
                    var manualTurns = 0
                    controller.onToolsInteraction = { event in
                        if case .scrollingBegan = event { manualTurns += 1 }
                    }

                    try #require(controller.turnPage(.next, animated: false))
                    let next = try await visibleLocator(model, controller)
                    #expect(next.visibleText.isEmpty == false)
                    #expect(next.visibleText != start.visibleText)
                    #expect(next.node != start.node || next.utf16Offset != start.utf16Offset)
                    if mode == .paged {
                        #expect(abs(next.scrollX - start.scrollX - Double(scroll.bounds.width)) < 1)
                        #expect(abs(next.scrollY - start.scrollY) < 1)
                    } else {
                        #expect(next.scrollY > start.scrollY)
                        #expect(abs(next.scrollX - start.scrollX) < 1)
                    }
                    let offset = scroll.contentOffset
                    await model.flush()
                    let saved = try #require(model.currentPosition)
                    #expect(saved.path == next.path && saved.node == next.node && saved.utf16Offset == next.utf16Offset)
                    #expect(scroll.contentOffset == offset)

                    try #require(controller.turnPage(.previous, animated: false))
                    let returned = try await visibleLocator(model, controller)
                    #expect(returned.path == start.path && returned.node == start.node && returned.utf16Offset == start.utf16Offset)
                    #expect(returned.visibleText == start.visibleText)
                    #expect(manualTurns == 2)
                    #expect(controller.documentLoadCount == loads)
                    #expect(model.autoRead.isRunning == false)
                    #expect(await model.close())
                }
            }
        }
    }

    @Test func epubAutoReadSuspensionPreservesViewportAndRejectsStaleLocatorAfterResume() async throws {
        try await withBook { service, id in
            try await withReader(service, id, .scroll, .reader) { model, controller in
                let middle = model.spine[1]
                model.navigateExplicitly(path: middle, fragment: "sec-mid", target: nil)
                try await until { model.presentationToken?.path == middle }
                let old = try await visibleLocator(model, controller)
                let owner = try #require(model.autoReadOwner)
                try #require(controller.turnPage(.next, animated: false))
                let beforeLock = try await visibleLocator(model, controller)
                try #require(beforeLock.path == middle && beforeLock.epoch == old.epoch)
                try #require(beforeLock.node != old.node || beforeLock.utf16Offset != old.utf16Offset)

                try #require(model.startAutoRead())
                try #require(model.autoRead.isRunning)
                await model.suspend()
                let saved = try #require(model.currentPosition)
                let lockedOffset = controller.webView.scrollView.contentOffset
                let loads = controller.documentLoadCount
                #expect(model.suspended && model.autoRead.isRunning == false)
                #expect(saved.path == middle && saved.node == beforeLock.node && saved.utf16Offset == beforeLock.utf16Offset)
                model.handleLocatorEvent(old)
                #expect(model.currentPosition == saved)
                #expect(model.autoReadStep(from: owner, distance: 400) == .stop)
                #expect(controller.webView.scrollView.contentOffset == lockedOffset)
                #expect(controller.documentLoadCount == loads)

                await model.resume()
                let resumed = try await visibleLocator(model, controller)
                try #require(resumed.epoch != old.epoch)
                #expect(resumed.path == saved.path && resumed.node == saved.node && resumed.utf16Offset == saved.utf16Offset)
                #expect(model.navigationRequest?.targetPosition == saved)
                #expect(model.autoRead.isRunning == false)
                let current = try #require(model.currentPosition)
                let offset = controller.webView.scrollView.contentOffset
                model.handleLocatorEvent(old)
                #expect(model.currentPosition == current)
                #expect(model.autoReadStep(from: owner, distance: 400) == .stop)
                #expect(controller.webView.scrollView.contentOffset == offset)
                #expect(controller.documentLoadCount == loads)
                #expect(await model.close())
            }
        }
    }

    /// Poll the same action as the clock. No synthetic delegate callback or assumed animation duration.
    private func requireOneLanding(_ model: EPUBReaderViewModel, owner: EPUBNavigationToken) async throws {
        var result = model.autoReadStep(from: owner, distance: 0)
        try #require(result == .waiting) // No second command on the same run-loop turn.
        try await until {
            if result == .waiting { result = model.autoReadStep(from: owner, distance: 0) }
            return result != .waiting
        }
        try #require(result == .advanced)
    }

    // A ready token alone does not mean WebKit has sampled the native scroll position yet.
    private func visibleLocator(
        _ model: EPUBReaderViewModel,
        _ controller: EPUBWebViewController,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> EPUBLocatorPayload {
        var settled: EPUBLocatorPayload?
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < deadline {
            if let token = model.presentationToken, !model.promotingVisibleChapter,
               let sample = await controller.sampleVisibleNow(),
               model.presentationToken == token, !model.promotingVisibleChapter,
               sample.sessionID == token.sessionID, sample.epoch == token.epoch, sample.path == token.path {
                let offset = controller.webView.scrollView.contentOffset
                if abs(sample.scrollX - Double(offset.x)) < 1, abs(sample.scrollY - Double(offset.y)) < 1 {
                    settled = sample
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(settled, "WebKit did not confirm the current viewport", sourceLocation: sourceLocation)
    }

    private func until(
        _ label: String = "condition",
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), "Timed out waiting for \(label)", sourceLocation: sourceLocation)
    }

    private func withBook(_ body: @MainActor (LibraryService, String) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root.appendingPathComponent("Managed")))
        let url = root.appendingPathComponent("Synthetic.epub")
        try EPUBUITestFixture.writeIllustratedEPUB(to: url)
        let result = try await service.prepareReadingImport(url: url, ticket: UUID(), budget: ReaderStoragePolicy.budget())
        guard case .completed(let receipt) = result else { throw EPUBError.invalidPackage }
        try await body(service, receipt.book.id)
    }

    private func withReader(_ service: LibraryService, _ id: String, _ mode: EPUBReadingMode, _ layout: EPUBLayoutMode,
                            sourceLocation: SourceLocation = #_sourceLocation,
                            _ body: @MainActor (EPUBReaderViewModel, EPUBWebViewController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, sourceLocation: sourceLocation)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 760)
        let model = EPUBReaderViewModel(bookID: id, service: service, readingMode: mode, layoutMode: layout)
        let controller = EPUBWebViewController()
        model.webView.attach(controller)
        controller.onLocatorEvent = model.handleLocatorEvent
        controller.onLoadFailure = model.handleLoadFailure
        controller.onPreloadFailure = model.handlePreloadFailure
        window.rootViewController = controller
        window.isHidden = false
        defer { controller.detachCallbacks(); window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        // This fixture measures motion on a mounted reader. Start the real content
        // process on its initial empty document before making the book request.
        // Do not navigate, change script permissions or manufacture a ready event.
        let label = "EPUB_MOTION layout=\(layout.rawValue) mode=\(mode.rawValue)"
        let start = ContinuousClock.now
        print("\(label) stage=webContent")
        let mounted = try #require(controller.webView, sourceLocation: sourceLocation)
        try #require(mounted.window === window, sourceLocation: sourceLocation)
        let documentReady = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Bool, Error>) in
            mounted.evaluateJavaScript("typeof document === 'object' && document.nodeType === 9") { value, error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume(returning: (value as? Bool) == true) }
            }
        }
        try #require(documentReady && controller.documentLoadCount == 0, sourceLocation: sourceLocation)
        try #require(model.presentationToken == nil && controller.renderedChapterPaths.isEmpty, sourceLocation: sourceLocation)
        let opening = ContinuousClock.now
        print("\(label) stage=open webContent=\(start.duration(to: opening))")
        let operation = "motion-\(layout.rawValue)-\(mode.rawValue)"
        var stage = "open"
        await model.load()
        do {
            try await until("withReader.ready \(operation)", sourceLocation: sourceLocation) {
                model.presentationToken != nil && controller.renderedChapterPaths.count == model.spine.count
            }
            print("\(label) stage=ready open=\(opening.duration(to: ContinuousClock.now)) chapters=\(controller.renderedChapterPaths.count)")
            stage = "motion"
            try await body(model, controller)
        } catch {
            print("EPUB_HOST_FAILURE operation=\(operation) stage=\(stage) site=\(sourceLocation.line)")
            #if DEBUG
            print("\(label) stage=error phase=\(controller.debugReadinessPhase) navigation=\(controller.debugNavigationOutcome) " +
                  "configure=\(controller.debugConfigureOutcome) locator=\(controller.debugLastLocatorKind) " +
                  "loads=\(controller.documentLoadCount) chapters=\(controller.renderedChapterPaths.count)/\(model.spine.count) " +
                  "deadline=\(controller.lastReadinessFailure != nil) mounted=\(controller.viewIfLoaded?.window != nil) " +
                  "active=\(controller.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive)")
            #endif
            if model.reader != nil { _ = await model.close() }
            throw error
        }
    }
}
