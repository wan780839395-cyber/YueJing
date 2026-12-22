import Combine
import Foundation
import os
import SwiftUI
@testable import ReaderDomain
import Testing
@testable import YueJing

@MainActor
struct StorySettingsPerformanceTests {
    // A first frame or a preset switch may still be reading variables when
    // the opening becomes eligible. Wait for the replacement task, never use
    // the temporary empty pipeline or reactivate its already captured page.
    @Test func cinemaWaitsForTheLiveRulesAndRejectsPendingFailedAndRetiredSnapshots() async throws {
        @MainActor final class Load {
            var state = StoryDisplayReadiness.loading
            var stamp = "old"
            var task: Task<Void, Never>?
        }
        let load = Load()
        let host = StoryCinemaDisplayHost(sessionID: UUID(), waiting: false,
            readiness: Binding(get: { load.state }, set: { load.state = $0 }),
            fingerprint: Binding(get: { load.stamp }, set: { load.stamp = $0 }),
            pipeline: .constant(.init()), turns: .constant([]))
        let early = host.projection()
        #expect(!host.waiting && !host.isReady)
        #expect(!early.isCurrent())
        load.task = Task { @MainActor in
            load.task = Task { @MainActor in
                load.state = .ready
                load.task = nil
            }
        }
        let first = try await host.forDirector { load.task }
        #expect(host.isReady)
        #expect(first.isCurrent())
        #expect(!early.isCurrent())
        load.state = .loading
        #expect(!host.isReady)
        #expect(!first.isCurrent())
        load.task = Task { @MainActor in
            load.state = .unavailable
            load.task = nil
        }
        await #expect(throws: StoryIllustrationDirector.Failure.displayChanged) {
            try await host.forDirector { load.task }
        }
        let failed = host.projection()
        load.stamp = "new"
        load.state = .ready
        let next = try await host.forDirector { load.task }
        #expect(next.isCurrent())
        #expect(!first.isCurrent() && !failed.isCurrent())
    }

    @Test func settingsPresentationStaysLocalAndDeliversOneDismissal() {
        let holder = StorySettingsPresentationHolder()
        let store = holder.store
        var theaterChanges = 0
        var hostChanges = 0
        let theater = holder.objectWillChange.sink { _ in theaterChanges += 1 }
        let host = store.objectWillChange.sink { _ in hostChanges += 1 }
        defer { theater.cancel(); host.cancel() }

        store.present()
        store.present()
        #expect(store.isPresented)
        #expect(hostChanges == 1)
        store.badgeSnapshot = StorySettingsBadgeSnapshot(recapEntryCount: 4)
        #expect(hostChanges == 2)

        var presentations = 0
        store.pendingDismissAction = { presentations += 1 }
        store.isPresented = false
        #expect(presentations == 0)
        var resumes = 0
        #expect(store.ownsSheet)
        store.completeDismissal { resumes += 1 }
        store.completeDismissal { resumes += 1 }
        #expect(presentations == 1 && resumes == 0 && !store.ownsSheet)
        store.present()
        store.isPresented = false
        store.completeDismissal { resumes += 1 }
        store.completeDismissal { resumes += 1 }
        #expect(resumes == 1)
        store.present()
        store.reset()
        store.completeDismissal { resumes += 1 }
        #expect(!store.ownsSheet && !store.isPresented && resumes == 1)
        #expect(theaterChanges == 0)
    }

    @Test func settingsImageStylePublishesOnlyRealChanges() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StoryImageStyleObservableStore(defaults: defaults)
        var changes = 0
        let subscription = store.objectWillChange.sink { _ in changes += 1 }
        defer { subscription.cancel() }
        store.reload()
        #expect(changes == 0)

        var custom = StoryImageStylePreset(id: "test-ink", name: "水墨", subtitle: "合成画风",
                                          promptTokens: String(repeating: "薄墨 ", count: 1_024))
        store.saveCustom(custom, selectImmediately: true)
        #expect(store.selectedPreset == custom)
        #expect(changes == 1)
        store.select(id: custom.id)
        store.reload()
        #expect(changes == 1)
        custom.promptTokens += "淡墨"
        store.saveCustom(custom)
        #expect(changes == 2)
        #expect(store.selectedPreset == custom)
        let reopened = StoryImageStyleObservableStore(defaults: defaults)
        #expect(reopened.selectedPreset == custom)
        store.deleteCustom(id: custom.id)
        #expect(changes == 3)
        #expect(store.selectedPreset == StoryImageStyleStore.selectedPreset(defaults: defaults))
        #expect(store.customPresets.isEmpty)
    }

    // Start at the same managed redraw as the inline card. Edit and pick
    // during the synthetic POST, not between constructing and saving a row.
    @Test func inFlightRedrawSurvivesAnEditAndNeverOverridesASubsequentPickAfterReentry() async throws {
        typealias Archive = StoryImageGalleryArchive
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNw7V0FAAKXAX0eZH16AAAAAElFTkSuQmCC"
        let bytes = try #require(Data(base64Encoded: png))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let cast = StoryCast(playerName: "旅人", characterName: "青禾", isPureTavern: true)
        enum Choice: Sendable { case none, earlier, reselect }
        let cases: [(Bool, Choice)] = [(true, .none), (true, .earlier), (true, .reselect), (false, .earlier)]
        for (edit, choice) in cases {
            let session = try await service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                profile: cast.applying(to: .init()), title: UUID().uuidString)
            let id = session.id
            defer { try? Archive.clear(sessionID: id) }
            let raw = try await service.writeStoryMessage("旧字。雨落窗前。[img: rain]", kind: .assistant, session: session, after: nil)
            let card: @Sendable (StoryTurn) -> StoryIllustrationScene = { turn in
                .init(source: .init(turn: turn), slot: "0-text-1", originalPrompt: "rain", imageIndex: 0, promptCount: 1)
            }
            let original = card(raw)
            let initial = try Archive.append(sessionID: id, scene: original, prompt: "first",
                basePrompt: "rain", styleID: "default", image: bytes)
            let picked = try #require(initial.first?.id)
            let next = try Archive.append(sessionID: id, scene: original, prompt: "second",
                basePrompt: "rain", styleID: "default", image: bytes, previousID: picked)
            let previous = try #require(next.first?.id)
            let manual: UUID? = switch choice {
            case .none: nil
            case .earlier: picked
            case .reselect: previous
            }
            let sends = OSAllocatedUnfairLock(initialState: 0)
            let fetch: StoryImageGenerator.Fetch = { request in
                sends.withLock { $0 += 1 }
                #expect(request.httpMethod == "POST" && request.url == endpoint)
                let current: StoryTurn
                if edit {
                    current = try await service.editStoryTurn(sessionID: id, turnID: raw.id, action: nil,
                        narration: "雨落窗前。[img: rain]", expected: raw)
                } else { current = raw }
                if let manual { _ = try Archive.select(manual, sessionID: id, for: card(current)) }
                return Data(#"{"data":[{"b64_json":"\#(png)"}]}"#.utf8)
            }
            let gallery = StoryGeneratedImageGalleryStore(transport: (.init(endpoint: endpoint, model: "test"), fetch))
            gallery.library = service.store
            await gallery.enterSession(id)?.value
            var browsed: UUID?
            let started = gallery.enqueueManagedGeneration(sessionID: id, scene: original, style: .builtInPresets[0],
                genre: .general, promptToUse: "rain", effectivePrompt: "rain", existingGalleryItemID: previous,
                forceRestart: true) { browsed = $0 }
            try #require(started)
            await gallery.waitForGeneration(sessionID: id, scene: original)
            #expect(gallery.generationStatus(for: id, scene: original) == nil)
            let reopened = try LibraryStore(root: root)
            let turns = try await reopened.storyTurns(sessionID: id)
            let current = try #require(turns.last)
            #expect(current.narration == (edit ? "雨落窗前。[img: rain]" : raw.narration))
            let again = StoryGeneratedImageGalleryStore()
            again.library = reopened
            await again.enterSession(id)?.value
            let versions = again.variants(sessionID: id, scene: card(current))
            let newest = try #require(versions.first)
            let expected = manual ?? newest.id
            #expect(browsed == (manual == nil ? newest.id : nil))
            #expect(versions.count == 3 && versions.map(\.id).suffix(2) == [previous, picked])
            #expect(versions.allSatisfy { $0.record.displayScene == card(current) })
            #expect(newest.record.scene == original && newest.record.take != nil && newest.record.previousImageID == previous)
            #expect(newest.record.prompt.contains("rain") && newest.record.basePrompt == "rain")
            let file = try #require(newest.url)
            #expect(try Data(contentsOf: file) == bytes)
            #expect(again.cachedItem(for: id, scene: card(current), prompt: "rain")?.id == expected)
            #expect(versions.filter(\.record.isSelected).map(\.id) == [expected])
            let sent = sends.withLock { $0 }
            #expect(sent == 1)
        }
    }

    @Test func galleryReentryRepairsOnlyLocalLinksAndCellReuseDoesNotRetry() async throws {
        typealias Archive = StoryImageGalleryArchive
        let gallery = StoryGeneratedImageGalleryStore()
        let id = UUID()
        defer { try? Archive.clear(sessionID: id) }
        let old = StoryTurn(id: UUID(), sequence: 6, action: "", narration: "旧字。窗外。[img: rain]")
        let new = StoryTurn(id: old.id, sequence: 6, action: "", narration: "窗外。[img: rain]")
        func frame(_ turn: StoryTurn) -> StoryIllustrationScene {
            StoryIllustrationScene(source: .init(turn: turn), slot: "0-text-1", originalPrompt: "rain",
                                   imageIndex: 0, promptCount: 1)
        }
        let pictures = try Archive.append(sessionID: id, scene: frame(old), prompt: "rain",
                                          basePrompt: "rain", styleID: "default", image: Data("fixture".utf8))
        let original = try #require(pictures.first)
        let file = try Archive.imageURL(for: original)
        let url = file.deletingLastPathComponent().appendingPathComponent("index.json")
        let backup = try Data(contentsOf: url)
        try Data("storage interrupted".utf8).write(to: url, options: .atomic)
        #expect(throws: (any Error).self) { _ = try Archive.reconcileEdit(from: old, to: new, sessionID: id) }

        let read = try #require(gallery.enterSession(id))
        await read.value
        #expect(gallery.errors[id] != nil)
        let waiting = try #require(gallery.linkIssues[id])
        #expect(waiting.includes(6))
        #expect(!waiting.includes(7))
        #expect(StoryGalleryLinkIssue.unreadable.includes(7))

        try backup.write(to: url, options: .atomic)
        // Scrolling across an existing cell must not retry the same disk fault.
        gallery.ensureLoaded(for: id)
        #expect(gallery.cachedItem(for: id, scene: frame(new), prompt: "rain") == nil)
        #expect(try Archive.pendingReconciliationSequences(sessionID: id) == [6])
        let reopened = try #require(gallery.enterSession(id))
        await reopened.value
        #expect(gallery.errors[id] == nil)
        #expect(gallery.linkIssues[id] == nil)
        #expect(gallery.cachedItem(for: id, scene: frame(new), prompt: "rain")?.id == original.id)
        #expect(gallery.items(for: id).count == 1)
        #expect(gallery.generationStatuses.isEmpty)
        #expect(gallery.enterSession(id) == nil)
        #expect(try Data(contentsOf: file) == Data("fixture".utf8))
    }

    @Test func settingsIllustrationRoutesLoadOffMainAndRespectDedicatedProfiles() async {
        let dedicated = await StoryIllustrationRouteSummary.load(hasDedicated: {
            #expect(Thread.isMainThread == false)
            return true
        }) { role in
            #expect(Thread.isMainThread == false)
            switch role {
            case .chat: return "chat"
            case .image: return "paint"
            case .director: return "scene"
            case .summary: Issue.record("Dedicated routing must skip the summary credential"); return nil
            }
        }
        #expect(dedicated.inlineModel == "chat")
        #expect(dedicated.imageModel == "paint")
        #expect(dedicated.directorLabel(followChat: true) == "专用 · scene")
        let unavailable = await StoryIllustrationRouteSummary.load(hasDedicated: { true }) { role in
            role == .chat ? "chat" : nil
        }
        #expect(unavailable.directorLabel(followChat: true) == nil)
        let summary = await StoryIllustrationRouteSummary.load(hasDedicated: { false }) { role in
            role == .summary ? "summary" : "chat"
        }
        #expect(summary.directorLabel(followChat: true) == "摘要 · summary")
        let unbound = await StoryIllustrationRouteSummary.load(hasDedicated: { false }) { role in
            role == .chat ? "chat" : nil
        }
        #expect(unbound.directorLabel(followChat: false) == nil)
        #expect(unbound.directorLabel(followChat: true) == "主对话 · chat")
        #expect(unbound.directorProblem(followChat: false) == StoryDirectorRouting.Issue.missingDirector.message)
        #expect(unavailable.directorProblem(followChat: true) == StoryDirectorRouting.Issue.unavailable(.director).message)
        let unreadable = await StoryIllustrationRouteSummary.load(hasDedicated: { false }) { role in
            if role == .summary || role == .image { throw StoryDirectorRouting.Issue.unavailable(role) }
            return "chat"
        }
        #expect(unreadable.inlineModel == "chat" && unreadable.imageModel == nil)
        #expect(unreadable.imageProblem == StoryDirectorRouting.Issue.unavailable(.image).message)
        #expect(unreadable.directorLabel(followChat: true) == nil)
        #expect(unreadable.directorProblem(followChat: true) == StoryDirectorRouting.Issue.unavailable(.summary).message)
    }
}
