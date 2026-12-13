import Foundation
import ReaderDomain
import Testing
import UIKit
@testable import YueJing

@MainActor
@Suite(.serialized)
struct TXTAutoReadingTests {
    @Test func playbackMovesTableAndBodyTouchOnlyPauses() async throws {
        try await withReader { model, controller, table, _, _ in
            let session = AutoReadSession()
            defer { session.stop() }
            controller.bindAutoReading(session)
            var anchors: [ReadingAnchor] = []
            controller.onAnchor = { value, windowID in
                anchors.append(value)
                model.visibleChanged(value, windowID: windowID)
            }
            let start = table.contentOffset.y
            controller.beginAutoReading()
            session.start(mode: .scroll) { model.advanceAutoReading(by: $0, in: controller) }
            try await waitUntil { table.contentOffset.y >= start + 2 }
            // Feed a burst of real one-pixel moves before the next display callback.
            let samples = anchors.count
            let pixel = 1 / max(1, table.traitCollection.displayScale)
            for _ in 0..<12 {
                try #require(model.advanceAutoReading(by: pixel, in: controller) == .advanced)
            }
            #expect(anchors.count - samples < 12)
            let expected = try #require(controller.visibleNavigationAnchor())
            let moved = table.contentOffset.y
            let point = CGPoint(x: 3, y: controller.view.bounds.midY)
            let bodyHit = try #require(controller.view.hitTest(point, with: nil))
            try #require(!bodyHit.isDescendant(of: table) && bodyHit !== controller.view)
            var toolEvents = 0
            controller.onToolsInteraction = { _ in toolEvents += 1 }
            // Exercise the actual hit target's touch-down handler, not a synthetic table pan.
            bodyHit.touchesBegan([], with: nil)
            #expect(!session.isRunning)
            #expect(anchors.last == expected)
            try await Task.sleep(for: .milliseconds(150))
            #expect(table.contentOffset.y == moved && toolEvents == 0)
            let manualHit = try #require(controller.view.hitTest(point, with: nil))
            #expect(manualHit === table || manualHit.isDescendant(of: table))
        }
    }

    @Test func boundaryWaitsForAppliedWindowThenStopsAtEOFAndSavesVisibleProgress() async throws {
        try await withReader { model, controller, table, service, book in
            var extensions = 0
            controller.onExtend = { anchor, id in
                extensions += 1
                model.extendWindow(anchor, windowID: id)
            }
            let initial = try #require(model.window)
            try #require(initial.hasNext)
            controller.beginAutoReading()
            for _ in 0..<20 {
                let window = try #require(model.window)
                let before = extensions
                // One large (clamped) move lets the test reach each real edge without wall-clock scrolling.
                try #require(model.advanceAutoReading(by: 100_000, in: controller) == .advanced)
                let bottom = table.contentOffset.y
                try #require(abs(bottom - (table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)) < 1)
                if !window.hasNext {
                    #expect(model.advanceAutoReading(by: 1, in: controller) == .stop)
                    #expect(extensions == before && extensions > 0 && table.contentOffset.y == bottom)
                    let expected = try #require(controller.visibleNavigationAnchor())
                    #expect(expected.rawByteOffset > initial.anchor.rawByteOffset)
                    try #require(await model.close())
                    let reopened = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
                    #expect(reopened.reading.anchor == expected)
                    try await reopened.close()
                    return
                }
                try #require(model.advanceAutoReading(by: 1, in: controller) == .waiting)
                #expect(model.advanceAutoReading(by: 1, in: controller) == .waiting)
                try await waitUntil { model.window?.id != window.id }
                #expect(model.advanceAutoReading(by: 1, in: controller) == .waiting) // Not yet applied.
                #expect(extensions == before + 1 && table.contentOffset.y == bottom)
                let next = try #require(model.window)
                #expect(next.anchor == controller.restorableAnchor())
                apply(next, model, controller)
            }
            Issue.record("Forward extension did not reach the end of the synthetic book")
        }
    }

    @Test func suspendPreservesTheLastVisibleLineAndRejectsLateProgress() async throws {
        try await withReader { model, controller, _, service, book in
            let initial = try #require(model.window)
            controller.beginAutoReading()
            try #require(model.advanceAutoReading(by: 180, in: controller) == .advanced)
            try #require(model.advanceAutoReading(by: 150, in: controller) == .advanced)
            let visible = try #require(controller.visibleNavigationAnchor())
            try #require(visible.rawByteOffset > initial.anchor.rawByteOffset)
            await model.suspend()
            #expect(model.suspended && !model.autoReadingAvailable)
            #expect(model.advanceAutoReading(by: 30, in: controller) == .stop)
            model.visibleChanged(initial.anchor, windowID: initial.id)
            await model.resume()
            try await waitUntil { model.window?.id != initial.id && !model.layoutNeedsRefresh }
            let restored = try #require(model.window)
            #expect(restored.anchor == visible)
            apply(restored, model, controller)
            #expect(controller.navigationTargetVisible && !model.autoRead.isRunning)
            model.visibleChanged(initial.anchor, windowID: initial.id)
            try #require(await model.close())
            let reopened = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
            #expect(reopened.reading.anchor == visible)
            try await reopened.close()
        }
    }

    @Test func manualDragDuringReflowKeepsTheCurrentLineAndRejectsOldWindows() async throws {
        try await withReader { model, controller, table, _, _ in
            let initial = try #require(model.window)
            controller.onSettled = model.scrollingEnded
            controller.scrollViewWillBeginDragging(table)
            model.resized(335)
            try #require(model.layoutNeedsRefresh)
            table.setContentOffset(CGPoint(x: 0, y: 280), animated: false)
            controller.scrollViewDidEndDragging(table, willDecelerate: false)
            let visible = try #require(controller.visibleNavigationAnchor())
            try #require(visible.rawByteOffset > initial.anchor.rawByteOffset)
            try await waitUntil { model.window?.id != initial.id && !model.layoutNeedsRefresh }
            let target = try #require(model.window)
            #expect(target.anchor == visible)
            #expect(model.advanceAutoReading(by: 1, in: controller) == .waiting)
            apply(target, model, controller)
            model.windowApplied(initial.id)
            model.visibleChanged(initial.anchor, windowID: initial.id)
            #expect(model.directoryAnchor() == visible && controller.navigationTargetVisible)
            #expect(model.advanceAutoReading(by: 2, in: controller) == .advanced)
        }
    }

    @Test func directShelfReopenRestoresAnchorAndRejectsStaleExit() async throws {
        let routes = BookReadingRouteOwner()
        try await withReader(routes: routes) { model, controller, table, service, book in
            let first = try #require(routes.presentation)
            routes.open(book: book, service: service)
            #expect(routes.presentation?.id == first.id)
            let window = try #require(controller.window)
            controller.scrollViewWillBeginDragging(table)
            table.setContentOffset(CGPoint(x: 0, y: 360), animated: false)
            controller.scrollViewDidEndDragging(table, willDecelerate: false)
            let visible = try #require(controller.visibleNavigationAnchor())
            try #require(visible.rawByteOffset > window.anchor.rawByteOffset)
            try #require(await model.close())
            routes.finishExit(first.id)
            try #require(routes.presentation == nil)

            routes.open(book: book, service: service)
            let next = try #require(routes.presentation)
            try #require(next.id != first.id)
            routes.finishExit(first.id)
            #expect(routes.presentation?.id == next.id)
            guard case .txt(let reopened) = next.content else { Issue.record("Expected TXT route"); return }
            reopened.model.resized(390); await reopened.model.load()
            try await waitUntil { reopened.model.window != nil && !reopened.model.loading }
            #expect(reopened.model.window?.anchor == visible)
            try #require(await reopened.model.close())
            routes.finishExit(next.id)
            #expect(routes.presentation == nil)
        }
    }

    private func apply(_ window: ReadingWindow, _ model: ReaderViewModel, _ controller: ReaderViewController) {
        controller.apply(window, userNavigation: false)
        model.viewport.applied(controller)
        model.windowApplied(window.id)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    private func withReader(routes: BookReadingRouteOwner? = nil, _ check: @MainActor (ReaderViewModel, ReaderViewController, UITableView, LibraryService, LibraryBook) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TXT-AutoRead-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Synthetic.txt")
        let text = "Chapter 1\n" + (1...200).map { "Line \($0) of the synthetic auto-reading fixture.\n" }.joined()
        try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: source)
        let service = LibraryService(store: try LibraryStore(root: root.appendingPathComponent("Managed")))
        let imported = try await service.prepareReadingImport(url: source, ticket: UUID(), budget: ReaderStoragePolicy.budget())
        guard case .completed(let receipt) = imported else { Issue.record("UTF-8 fixture did not import"); return }
        let model: ReaderViewModel
        if let routes {
            routes.open(book: receipt.book, service: service)
            let route = try #require(routes.presentation)
            guard case .txt(let txt) = route.content else { Issue.record("Expected TXT fixture"); return }
            model = txt.model
        } else {
            model = ReaderViewModel(bookID: receipt.book.id, service: service)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIWindow(windowScene: scene), controller = ReaderViewController()
        host.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        host.rootViewController = controller; host.isHidden = false
        defer { host.isHidden = true; host.rootViewController = nil }
        controller.view.frame = host.bounds; controller.view.layoutIfNeeded()
        model.viewport.attach(controller)
        controller.onAnchor = model.visibleChanged
        do {
            model.resized(390); await model.load()
            try await waitUntil { model.window != nil && !model.loading }
            let initial = try #require(model.window)
            apply(initial, model, controller)
            let table = try #require(controller.view.subviews.compactMap { $0 as? UITableView }.first)
            try await check(model, controller, table, service, receipt.book)
            if model.window != nil { _ = await model.close() }
        } catch {
            _ = await model.close()
            throw error
        }
    }
}
