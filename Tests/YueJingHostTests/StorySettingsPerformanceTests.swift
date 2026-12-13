import Combine
import Foundation
import ReaderDomain
import Testing
@testable import YueJing

@MainActor
struct StorySettingsPerformanceTests {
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
    }
}
