import Foundation
import ReaderDomain
import Testing
import UIKit
@testable import YueJing

@MainActor
@Suite(.serialized)
struct ReaderBookmarkTests {
    @Test func bookmarkVisibleCaptureAndMutationsDoNotSaveProgress() async throws {
        try await withReader { model, controller, service, book in
            let visible = try #require(controller.bookmarkAnchor())
            #expect(visible.lineFraction == 0)
            let presentation = UUID()
            model.beginBookmarkPanel(presentation)
            #expect(model.bookmarks.canAdd)
            model.bookmarks.add(name: String(repeating: "a", count: 81))
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.message != nil && model.bookmarks.canAdd)
            model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.total == 0)
            model.bookmarks.add()
            try await waitUntil { !model.bookmarks.isBusy }
            let saved = try #require(model.bookmarks.page?.items.first)
            #expect(saved.rawByteOffset == visible.rawByteOffset)
            #expect(model.bookmarks.page?.total == 1 && !model.bookmarks.canAdd)
            model.bookmarks.add() // Disabled duplicate intent cannot create another row.
            #expect(model.bookmarks.page?.total == 1)
            let originalWindow = try #require(model.window)
            let table = try #require(controller.view.subviews.first { $0 is UITableView } as? UITableView)
            let secondLine = try #require(originalWindow.slices.first?.lines.dropFirst().first)
            model.endBookmarkPanel(presentation)
            // One line, not a chapter or a large scroll threshold.
            table.setContentOffset(CGPoint(x: 0, y: CGFloat(secondLine.top) - table.adjustedContentInset.top + 1), animated: false)
            let nearby = try #require(controller.bookmarkAnchor())
            #expect(nearby.rawByteOffset == secondLine.rawByteStart)
            #expect(nearby.rawByteOffset != visible.rawByteOffset)
            let nearbyPanel = UUID()
            model.beginBookmarkPanel(nearbyPanel)
            model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.canAdd)
            model.bookmarks.add()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.total == 2)
            let second = try #require(model.bookmarks.page?.items.first { $0.id != saved.id })
            #expect(second.chapterTitleSnapshot == saved.chapterTitleSnapshot)
            #expect(second.rawByteOffset == nearby.rawByteOffset)
            model.bookmarks.rename(second, name: "  同章第二处 👩‍💻  ")
            try await waitUntil { !model.bookmarks.isBusy }
            let renamed = try #require(model.bookmarks.page?.items.first { $0.id == second.id })
            #expect(renamed.customName == "同章第二处 👩‍💻")
            #expect(renamed.rawByteOffset == second.rawByteOffset && renamed.createdAt == second.createdAt)
            model.bookmarks.rename(renamed, name: "\n ")
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.items.first { $0.id == second.id }?.customName == nil)
            model.bookmarks.delete(second)
            try await waitUntil { !model.bookmarks.isBusy }
            model.endBookmarkPanel(nearbyPanel)
            apply(originalWindow, to: model, controller: controller, navigation: false)
            model.beginBookmarkPanel(presentation)
            model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            model.bookmarks.delete(saved)
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.total == 0 && model.bookmarks.canAdd)
            model.bookmarks.add(name: "  创建时直接命名  ")
            try await waitUntil { !model.bookmarks.isBusy }
            let direct = try #require(model.bookmarks.page?.items.first)
            #expect(direct.displayTitle == "创建时直接命名" && direct.rawByteOffset == visible.rawByteOffset)
            model.endBookmarkPanel(presentation)
            model.beginBookmarkPanel(UUID()); model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.items.first?.customName == "创建时直接命名")
            model.bookmarks.delete(direct)
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(await model.close())
            let reopened = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
            #expect(reopened.reading.anchor == nil)
            #expect(try await reopened.bookmarkPage(start: 0, request: BookmarkRequest()).total == 0)
            try await reopened.close()
        }
    }

    @Test func bookmarkQueuedCancellationAndOldDismissCannotAffectNewPanel() async throws {
        try await withReader { model, _, _, _ in
            let old = UUID(), current = UUID()
            model.beginBookmarkPanel(old)
            #expect(model.bookmarks.canAdd)
            model.bookmarks.add()
            model.endBookmarkPanel(old) // Synchronous revocation before the MainActor task runs.
            model.beginBookmarkPanel(current)
            model.endBookmarkPanel(old)
            #expect(model.bookmarks.presentationID == current)
            model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.total == 0)
            #expect(model.bookmarks.message == nil)
            #expect(model.bookmarks.canAdd)
            model.bookmarks.invalidatePosition()
            #expect(!model.bookmarks.canAdd && model.bookmarks.positionMessage != nil)
            model.bookmarks.add()
            #expect(!model.bookmarks.isBusy && model.bookmarks.page?.total == 0)
            model.refreshBookmarkCapture(current)
            #expect(model.bookmarks.canAdd)
            model.endBookmarkPanel(old)
            #expect(model.bookmarks.presentationID == current)
            model.bookmarks.add(name: "不应创建")
            model.endBookmarkPanel(current)
            model.beginBookmarkPanel(UUID()); model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.page?.total == 0)
        }
    }

    @Test func bookmarkPreparationPreservesWindowUntilExactApplication() async throws {
        try await withReader { model, controller, service, book in
            let original = try #require(model.window)
            let table = try #require(controller.view.subviews.first { $0 is UITableView } as? UITableView)
            #expect(table.contentSize.height > table.bounds.height + 600)
            // Read-only capture of a distant visible line; no synthetic user-progress callback.
            table.setContentOffset(CGPoint(x: 0, y: 600), animated: false)
            table.layoutIfNeeded()
            let distant = try #require(controller.bookmarkAnchor())
            #expect(distant.rawByteOffset > original.anchor.rawByteOffset)
            let first = UUID()
            model.beginBookmarkPanel(first); model.bookmarks.add()
            try await waitUntil { !model.bookmarks.isBusy }
            let saved = try #require(model.bookmarks.page?.items.first)
            model.endBookmarkPanel(first)
            apply(original, to: model, controller: controller, navigation: false)
            let presentation = UUID()
            model.beginBookmarkPanel(presentation)
            // A real position revision after panel opening must not poison a fresh jump request.
            let changed = ReadingAnchor(bookID: original.anchor.bookID, versionID: original.anchor.versionID,
                rawByteOffset: original.anchor.rawByteOffset, lineFraction: 0.25)
            model.visibleChanged(changed, windowID: original.id)
            #expect(!model.bookmarks.canAdd)
            let beforeFailure = controller.restorableAnchor()
            await #expect(throws: LibraryError.invalidAnchor) {
                try await model.prepareBookmarkWindow(id: UUID().uuidString, presentation: presentation, request: BookmarkRequest())
            }
            #expect(model.window?.id == original.id && controller.restorableAnchor() == beforeFailure)
            model.refreshBookmarkCapture(presentation)
            #expect(model.bookmarks.canAdd)
            model.visibleChanged(changed, windowID: original.id) // Equivalent UIKit callback.
            #expect(model.bookmarks.canAdd)
            // Invalidate again so the following successful prepare proves separation from add capture.
            model.visibleChanged(original.anchor, windowID: original.id)
            #expect(!model.bookmarks.canAdd)
            let prepared = try await model.prepareBookmarkWindow(id: saved.id, presentation: presentation, request: BookmarkRequest())
            #expect(prepared.anchor.rawByteOffset == distant.rawByteOffset)
            #expect(model.window?.id == original.id && controller.window?.id == original.id)
            #expect(!model.applyBookmarkWindow(prepared, presentation: UUID()))
            #expect(model.window?.id == original.id)
            #expect(model.applyBookmarkWindow(prepared, presentation: presentation))
            #expect(controller.window?.id == original.id) // Model installation is not UIKit application.
            model.endBookmarkPanel(presentation)
            apply(prepared, to: model, controller: controller, navigation: true)
            let applied = try #require(controller.restorableAnchor())
            #expect(applied.rawByteOffset == distant.rawByteOffset)
            #expect(await model.close()) // Original final-save path persists only the applied target.
            let reopened = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
            #expect(reopened.reading.anchor?.rawByteOffset == applied.rawByteOffset)
            try await reopened.close()
        }
        try await withReader { model, controller, service, book in
            let original = try #require(model.window)
            let table = try #require(controller.view.subviews.first { $0 is UITableView } as? UITableView)
            let line = try #require(original.slices.first?.lines.dropFirst().first)
            table.setContentOffset(CGPoint(x: 0, y: CGFloat(line.top) - table.adjustedContentInset.top + 1), animated: false)
            let nearby = try #require(controller.bookmarkAnchor())
            #expect(nearby.rawByteOffset == line.rawByteStart)
            let first = UUID()
            model.beginBookmarkPanel(first); model.bookmarks.add()
            try await waitUntil { !model.bookmarks.isBusy }
            let saved = try #require(model.bookmarks.page?.items.first)
            model.bookmarks.rename(saved, name: "附近跳转")
            try await waitUntil { !model.bookmarks.isBusy }
            model.endBookmarkPanel(first)
            apply(original, to: model, controller: controller, navigation: false)
            let jump = UUID()
            model.beginBookmarkPanel(jump)
            let prepared = try await model.prepareBookmarkWindow(id: saved.id, presentation: jump, request: BookmarkRequest())
            #expect(model.applyBookmarkWindow(prepared, presentation: jump))
            model.endBookmarkPanel(jump)
            apply(prepared, to: model, controller: controller, navigation: true)
            #expect(controller.bookmarkAnchor()?.rawByteOffset == nearby.rawByteOffset)
            #expect(await model.close())
            let reopened = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
            #expect(reopened.reading.anchor?.rawByteOffset == nearby.rawByteOffset)
            #expect(try await reopened.bookmarkPage(start: 0, request: BookmarkRequest()).items.first?.customName == "附近跳转")
            try await reopened.close()
        }
    }

    @Test func bookmarkReflowAndOwnerReplacementRevokeCapturedAndPreparedPositions() async throws {
        try await withReader { model, controller, _, _ in
            let presentation = UUID()
            model.beginBookmarkPanel(presentation); model.bookmarks.add()
            try await waitUntil { !model.bookmarks.isBusy }
            let saved = try #require(model.bookmarks.page?.items.first)
            let prepared = try await model.prepareBookmarkWindow(id: saved.id, presentation: presentation, request: BookmarkRequest())
            model.resized(430)
            #expect(!model.bookmarks.canAdd && model.bookmarks.positionMessage != nil)
            #expect(!model.applyBookmarkWindow(prepared, presentation: presentation))
            try await waitUntil { model.window?.id != controller.window?.id }
            let reflowed = try #require(model.window)
            // The viewport has not yet applied the new layout, but still owns this panel.
            model.windowApplied(reflowed.id)
            #expect(model.bookmarks.owns(presentation) && !model.bookmarks.canAdd)
            apply(reflowed, to: model, controller: controller, navigation: false)
            // Old prepared result stays rejected, but a NEW request after reflow is valid.
            #expect(!model.applyBookmarkWindow(prepared, presentation: presentation))
            let refreshed = try await model.prepareBookmarkWindow(id: saved.id, presentation: presentation, request: BookmarkRequest())
            #expect(refreshed.anchor.rawByteOffset == saved.rawByteOffset)
            #expect(model.window?.id == reflowed.id)
            model.endBookmarkPanel(presentation)
            let current = UUID()
            model.beginBookmarkPanel(current)
            let displaced = try await model.prepareBookmarkWindow(
                id: saved.id, presentation: current, request: BookmarkRequest())
            let replacement = ReaderViewController()
            model.viewport.attach(replacement)
            #expect(replacement.window == nil)
            #expect(!model.bookmarks.owns(current) && !model.bookmarks.canAdd)
            await #expect(throws: LibraryError.invalidAnchor) {
                try await model.prepareBookmarkWindow(id: saved.id, presentation: current, request: BookmarkRequest())
            }
            model.windowApplied(reflowed.id)
            #expect(model.bookmarks.presentationID == nil)
            #expect(!model.applyBookmarkWindow(displaced, presentation: current))
            #expect(model.window?.id == reflowed.id && replacement.window == nil)

            // A late close or repeat callback cannot cancel a new owner's queued load.
            let pending = UUID()
            model.beginBookmarkPanel(pending)
            model.bookmarks.show()
            model.endBookmarkPanel(current)
            model.windowApplied(reflowed.id)
            #expect(model.bookmarks.owns(pending) && model.bookmarks.isBusy)
            #expect(model.viewport.controller === replacement && !model.bookmarks.canAdd)
            model.viewport.attach(controller)
            model.windowApplied(reflowed.id)
            #expect(model.bookmarks.presentationID == nil && !model.bookmarks.isBusy)
            let restored = UUID()
            model.beginBookmarkPanel(restored)
            model.endBookmarkPanel(pending)
            model.windowApplied(displaced.id)
            model.bookmarks.show()
            try await waitUntil { !model.bookmarks.isBusy }
            #expect(model.bookmarks.owns(restored))
            #expect(model.bookmarks.page?.items.first?.id == saved.id)
            model.beginBookmarkPanel(UUID())
            model.viewport.setInteractionActive(false)
            #expect(!model.bookmarks.canAdd)
            await model.suspend()
            #expect(model.bookmarks.presentationID == nil && !model.bookmarks.isBusy)
        }
    }

    @Test func txtSearchReturnConsumesExactVisibleAnchorOnlyAfterActiveWindowApplication() async throws {
        try await withReader { model, controller, _, _ in
            let original = try #require(model.window)
            let table = try #require(controller.view.subviews.first { $0 is UITableView } as? UITableView)
            let line = try #require(original.slices.first?.lines.dropFirst().first)
            table.setContentOffset(CGPoint(x: 0, y: CGFloat(line.top) - table.adjustedContentInset.top + 1), animated: false)
            let origin = try #require(controller.visibleNavigationAnchor())
            try #require(origin.rawByteOffset == line.rawByteStart && origin.lineFraction > 0)

            @MainActor func select(_ query: String) async throws -> ReadingWindow {
                let panel = UUID()
                model.beginBookmarkPanel(panel)
                defer { model.endBookmarkPanel(panel) }
                let results = try await model.searchBook(query)
                let hit = try #require(results.hits.first)
                let window = try await model.prepareSearchWindow(hit)
                try #require(model.applyBookmarkWindow(window, presentation: panel))
                return window
            }

            let first = try await select("BOOKMARK_LINE_160")
            model.windowApplied(first.id) // Model installed it; UIKit hasn't.
            #expect(!model.canReturnFromSearch)
            apply(first, to: model, controller: controller, navigation: true)
            try #require(model.canReturnFromSearch)
            let second = try await select("BOOKMARK_LINE_240")
            apply(second, to: model, controller: controller, navigation: true)

            await model.returnFromSearch()
            let interrupted = try #require(model.window)
            #expect(interrupted.anchor == origin)
            model.viewport.setInteractionActive(false)
            apply(interrupted, to: model, controller: controller, navigation: true)
            model.viewport.setInteractionActive(true)
            #expect(model.canReturnFromSearch)

            await model.returnFromSearch()
            let retry = try #require(model.window)
            #expect(retry.id != interrupted.id && retry.anchor == origin)
            apply(retry, to: model, controller: controller, navigation: true)
            #expect(!model.canReturnFromSearch)

            let obsolete = try await select("BOOKMARK_LINE_160")
            apply(obsolete, to: model, controller: controller, navigation: true)
            try #require(model.canReturnFromSearch)
            await model.retry() // Reopens the same book with a new reader session.
            try await waitUntil { model.window != nil && !model.loading }
            model.windowApplied(obsolete.id)
            #expect(model.window?.id != obsolete.id && !model.canReturnFromSearch)
        }
    }

    private func apply(_ window: ReadingWindow, to model: ReaderViewModel,
                       controller: ReaderViewController, navigation: Bool) {
        // Same ordering as ReaderViewport.updateUIViewController, without appearance fabrication.
        model.viewport.onNextRestoreIsNavigation = false
        controller.apply(window, userNavigation: navigation)
        model.viewport.applied(controller)
        model.windowApplied(window.id)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "The actual asynchronous operation did not finish within ten seconds")
    }

    private func withReader(_ check: @MainActor (ReaderViewModel, ReaderViewController, LibraryService, LibraryBook) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("YueJing-Bookmark-Host-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Synthetic.txt")
        let text = "Chapter 1 BOOKMARK_HOST\n" + (1...300).map { "BOOKMARK_LINE_\($0) Synthetic visible anchor and persistence content.\n" }.joined()
        try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: source)
        let service = LibraryService(store: try LibraryStore(root: root.appendingPathComponent("Managed")))
        let imported = try await service.prepareReadingImport(url: source, ticket: UUID(), budget: ReaderStoragePolicy.budget())
        guard case .completed(let receipt) = imported else {
            Issue.record("Synthetic UTF-8 BOM unexpectedly required selection"); return
        }
        let model = ReaderViewModel(bookID: receipt.book.id, service: service)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIWindow(windowScene: scene), controller = ReaderViewController()
        host.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        host.rootViewController = controller; host.isHidden = false
        defer { host.isHidden = true; host.rootViewController = nil }
        controller.view.frame = host.bounds; controller.view.layoutIfNeeded()
        model.viewport.attach(controller)
        controller.onAnchor = { [weak model] in model?.visibleChanged($0, windowID: $1) }
        do {
            model.resized(390); await model.load()
            try await waitUntil { model.window != nil && !model.loading }
            let rendered = try #require(model.window)
            apply(rendered, to: model, controller: controller, navigation: false)
            try #require(controller.bookmarkAnchor() != nil)
            try await check(model, controller, service, receipt.book)
            _ = await model.close()
        } catch {
            _ = await model.close()
            throw error
        }
    }
}
