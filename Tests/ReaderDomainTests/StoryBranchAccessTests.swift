import Foundation
import Testing
@testable import ReaderDomain

struct StoryBranchAccessTests {
    private func populated() -> StoryCharacterProfile {
        var cast = StoryCast(playerName: "客")
        for _ in 0..<2 {
            var member = StoryCastMember(name: "客人")
            member.card.sourceID = "source"
            member.card.helperScripts = [.init(id: "x", name: "note", content: "/* a */", enabled: true)]
            member.card.helperScriptsAllowed = true
            member.modelProfileID = UUID()
            cast.add(member)
        }
        return cast.applying(to: .init())
    }

    @Test func oldFrameKeepsPastStoryAndPresentChoicesByIdentity() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let parent = try await f.service.startStory(book: nil, roleKind: .original, roleName: "客", premise: "", profile: populated())
        _ = try await f.store.playStoryTurn(sessionID: parent.id, expectedCount: 0, action: "step")
        var cast = StoryCast(session: parent)
        cast.members[0].card.helperScriptsAllowed = false
        cast.members[0].modelProfileID = nil
        cast.members[0].includeWorldBook = false
        cast.members[0].card.description = "only after first turn"
        cast.members[1].card.mutedScriptIDs = ["x"]
        cast.members.swapAt(0, 1)
        let changed = try await f.service.updateStoryCast(cast, expected: parent)
        let child = try await f.service.forkStory(sessionID: changed.id, after: 0, expectedCount: 1)
        let restored = try #require(child.profile?.cast?.members)
        #expect(restored.map(\.id) == [cast.members[1].id, cast.members[0].id])
        #expect(restored[0].card.description.isEmpty && restored[0].card.helperScriptsAllowed == false)
        #expect(restored[0].modelProfileID == nil && !restored[0].includeWorldBook)
        #expect(restored[1].card.helperScriptsAllowed == true && restored[1].card.enabledHelperScripts.isEmpty)
        #expect(restored[1].modelProfileID == cast.members[0].modelProfileID)
    }

    @Test func changedScriptOrMissingMemberCannotRestoreAnOldGrant() throws {
        let recorded = populated()
        var changed = recorded
        changed.cast?.members[0].card.helperScripts = [.init(id: "x", name: "note", content: "/* b */", enabled: true)]
        changed.cast?.members[0].card.helperScriptsAllowed = true
        changed.cast?.members.removeLast()
        let restored = StoryBranchAccess.restoring(recorded, current: changed)
        let cast = try #require(restored.cast)
        #expect(cast.members.allSatisfy { $0.card.enabledHelperScripts.isEmpty })
        #expect(cast.members[1].modelProfileID == nil)
        let first = try #require(cast.members.first?.card)
        #expect(first.helperScripts?.first?.content == "/* a */")
    }

    @Test func legacySingleCardUsesCurrentSwitchAndNeverMatchesAnotherSource() throws {
        let source = try #require(populated().tavernCard)
        let recorded = StoryCharacterProfile(tavernCard: source)
        var current = recorded
        current.tavernCard?.helperScriptsAllowed = false
        let muted = StoryBranchAccess.restoring(recorded, current: current)
        #expect(muted.tavernCard?.helperScriptsAllowed == false)
        current.tavernCard?.sourceID = "replacement"
        current.tavernCard?.helperScriptsAllowed = true
        #expect(StoryBranchAccess.restoring(recorded, current: current).tavernCard?.helperScriptsAllowed == nil)
        #expect(StoryBranchAccess.restoring(recorded, current: nil).tavernCard?.helperScriptsAllowed == nil)
    }
}
