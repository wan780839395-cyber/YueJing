import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetSwitchTests {
    @Test func onlyOneSelectableNameCanIdentifyASwitchTarget() {
        let good = StoryPresetSummary(id: "a", name: "Target", canSelect: true)
        let duplicate = StoryPresetSummary(id: "b", name: "Target", canSelect: true)
        let blocked = StoryPresetSummary(id: "c", name: "Other", canSelect: false)
        #expect(StoryPresetSwitchRequest.resolve(" Target\n", in: [good, blocked]) == good)
        #expect(StoryPresetSwitchRequest.resolve("Target", in: [duplicate, good]) == nil)
        #expect(StoryPresetSwitchRequest.resolve("Other", in: [good, blocked]) == nil)
        #expect(StoryPresetSwitchRequest.resolve(" ", in: [good]) == nil)
        #expect(StoryPresetSwitchRequest.resolve("a", in: [good]) == nil)
    }

    @Test func switchingOrDisablingGlobalSelectionInvalidatesTheOldPage() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let request = StoryPresetSwitchRequest(sessionID: UUID(), sessionPresetID: "a", sourceID: "a",
                                               target: .init(id: "b", name: "Target", canSelect: true))
        #expect(request.isCurrent(defaults: defaults))
        defaults.set("new", forKey: "story.globalPresetID")
        #expect(!request.isCurrent(defaults: defaults))
        defaults.set("a", forKey: "story.globalPresetID")
        defaults.set(true, forKey: "story.globalPresetDisabled")
        #expect(!request.isCurrent(defaults: defaults))
    }

    @Test func nativeReviewNeverChangesSelectionAndStaleContentCannotBeConfirmed() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let book = try await fixture.install(fixture.archive()).book
        let room = try await fixture.service.startStory(book: book, roleKind: .original, roleName: "P", premise: "")
        let source = #"{"prompts":[{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}"#
        let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Target")
        var target = try await fixture.store.saveStoryPreset(preset)
        let request = StoryPresetSwitchRequest(sessionID: room.id, sessionPresetID: nil, sourceID: nil, target: target.summary)
        let reviewed = try await fixture.store.reviewStoryPresetSwitch(request)
        #expect(reviewed.automaticScripts == 0 && !reviewed.processors)
        _ = try await fixture.store.reviewStoryPresetSwitch(request, confirming: reviewed)
        target.spresetJSON = #"{"OutputPreprocessing":{"enabled":true,"script":"return value"}}"#
        _ = try await fixture.service.updateStoryPresetVersion(target)
        await #expect(throws: StoryPresetStorageError.self) {
            try await fixture.store.reviewStoryPresetSwitch(request, confirming: reviewed)
        }
        let updated = try await fixture.store.reviewStoryPresetSwitch(request)
        #expect(updated.processors)
        let fresh = try await fixture.store.storyCastSnapshot(room.id)
        #expect(fresh.presetID == nil)
        let stale = StoryPresetSwitchRequest(sessionID: room.id, sessionPresetID: "different", sourceID: nil, target: target.summary)
        await #expect(throws: StoryPresetStorageError.self) {
            try await fixture.store.reviewStoryPresetSwitch(stale)
        }
    }
}
