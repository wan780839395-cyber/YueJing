import Foundation
import Testing
@testable import ReaderDomain

struct StoryCardExtensionAccessTests {
    typealias Access = StoryCardExtensionAccess
    private let original = "source"
    private let field = "Planner"

    @Test func extractedFieldsOmitActiveContentAndRecognizedCredentials() throws {
        let data = Data(#"""
        {"extensions":{"overlap":{"count":0},"Addon":{"mode":1}},
         "data":{"extensions":{"world":"book","tavern_helper":{"scripts":[{}]},"regex_scripts":[{}],
            "xiaobaix-tasks":{"tasks":[{}]},"overlap":{"count":3},"__proto__":{"id":0},
            "Planner":{"lane":[{"secret":"removed","key":"weather","customAPI":{"url":"removed","model":"active"}},
                               {"provider_api_key":"removed","clientSecret":"removed"}]}}}}
        """#.utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let values = try StoryCharacterCardArchive.extensionFields(in: object, only: nil)
        #expect(Set(values.keys) == ["Addon", "overlap", "Planner"])
        let plan = String(decoding: try #require(values[field]), as: UTF8.self)
        #expect(!plan.contains("removed") && plan.contains("weather") && plan.contains("active"))
        let overlap = try #require(values["overlap"])
        #expect(try JSONDecoder().decode([String: Int].self, from: overlap)["count"] == 3)
        let selected = try StoryCharacterCardArchive.extensionFields(in: object, only: [field])
        #expect(Array(selected.keys) == [field])
    }

    @MainActor
    @Test func twoMembersWithSameCardAndAForkDoNotShareAccessRights() throws {
        let suite = "test.card.grants." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let session = UUID(), first = UUID(), second = UUID()
        let target = Access(sessionID: session, memberID: first, sourceID: original, defaults: preferences)
        let other = Access(sessionID: session, memberID: second, sourceID: original, defaults: preferences)
        try target.replacing([field: .edit, "ReadOnly": .read], defaults: preferences)
        try other.replacing(["Local": .read], defaults: preferences)
        let loaded = Access(sessionID: session, memberID: first, sourceID: original, defaults: preferences)
        #expect(loaded.modes == [field: .edit, "ReadOnly": .read])
        let fork = Access(sessionID: UUID(), memberID: first, sourceID: original, defaults: preferences)
        let replacement = Access(sessionID: session, memberID: first, sourceID: "another", defaults: preferences)
        #expect(fork.modes.isEmpty && replacement.modes.isEmpty)
        #expect(fork.stateKey(field) == target.stateKey(field))
        #expect(target.stateKey(field) != other.stateKey(field))
        #expect(replacement.stateKey(field) != target.stateKey(field))
        #expect(throws: Access.Failure.stale) { try target.replacing([:], defaults: preferences) }
        try loaded.replacing([:], defaults: preferences)
        #expect(Access(sessionID: session, memberID: first, sourceID: original, defaults: preferences).modes.isEmpty)
        #expect(Access(sessionID: session, memberID: second, sourceID: original, defaults: preferences).modes == ["Local": .read])
        Access.clear(sessionID: session, defaults: preferences)
        #expect(Access(sessionID: session, memberID: second, sourceID: original, defaults: preferences).modes.isEmpty)
    }

    @MainActor
    @Test func writesRequireTheCurrentMemberAndRevisionAndDistinguishUnsetFromNull() throws {
        let suite = "test.card.extension." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = UUID(), actorID = UUID()
        let setup = Access(sessionID: session, memberID: actorID, sourceID: original, defaults: defaults)
        try setup.replacing([field: .edit, "ReadOnly": .read], defaults: defaults)
        let live = Access(sessionID: session, memberID: actorID, sourceID: original, defaults: defaults)
        let fields = [field: Data("7".utf8), "Private": Data("9".utf8), "ReadOnly": Data("3".utf8)]
        var state: Access.State = [:]
        let visible = try live.projection(original: fields, state: state)
        let initial = try #require(visible["fields"] as? [String: Int])
        #expect(initial == [field: 7, "ReadOnly": 3])
        var request: [String: Any] = ["field": field, "avatar": actorID.uuidString + ".png",
                                      "fingerprint": live.fingerprint, "revision": "", "value": NSNull()]
        func fail(_ key: String, _ value: Any) throws {
            var stale = request
            stale[key] = value
            _ = try live.modification(stale, state: state)
        }
        #expect(throws: Access.Failure.inaccessible) { try fail("avatar", "other.png") }
        #expect(throws: Access.Failure.inaccessible) { try fail("field", "ReadOnly") }
        #expect(throws: Access.Failure.inaccessible) { try fail("fingerprint", setup.fingerprint) }
        #expect(throws: Access.Failure.invalid) { try fail("value", ["headers": ["authorization": "rejected"]]) }
        let change = try live.modification(request, state: state)
        state[change.key] = change.record
        #expect(throws: Access.Failure.stale) { _ = try live.modification(request, state: state) }
        let current = try live.projection(original: fields, state: state)
        let published = try #require(current["fields"] as? [String: Any])
        #expect(published[field] is NSNull)
        request["revision"] = change.record["revision"]
        request["deleted"] = true
        let deletion = try live.modification(request, state: state)
        state[change.key] = deletion.record
        let reset = try live.projection(original: fields, state: state)
        #expect((reset["fields"] as? [String: Int]) == ["ReadOnly": 3])
        #expect(!initial.keys.contains("Private") && !reset.keys.contains("Private"))
    }

    @MainActor
    @Test func speakerPortraitIsOptionalAndScopedIndependentlyFromPluginFields() throws {
        let suite = "test.card.portrait." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let session = UUID(), actorID = UUID()
        func read(_ id: UUID) -> Access {
            Access(sessionID: session, memberID: id, sourceID: original, defaults: preferences)
        }
        let first = read(actorID)
        #expect(!first.sharesPortrait && first.modes.isEmpty)
        try first.replacing([:], sharesPortrait: true, defaults: preferences)
        let second = read(actorID)
        #expect(second.sharesPortrait && second.modes.isEmpty && first.fingerprint != second.fingerprint)
        #expect(!read(UUID()).sharesPortrait)
        let branch = Access(sessionID: UUID(), memberID: actorID, sourceID: original, defaults: preferences)
        #expect(!branch.sharesPortrait)
        let noSource = Access(sessionID: session, memberID: actorID, sourceID: nil, defaults: preferences)
        #expect(throws: Access.Failure.invalid) { try noSource.replacing([:], sharesPortrait: true, defaults: preferences) }
        try second.replacing([field: .read], defaults: preferences)
        #expect(read(actorID).sharesPortrait && read(actorID).modes == [field: .read])
        try read(actorID).replacing([:], sharesPortrait: false, defaults: preferences)
        #expect(read(actorID) == first)
    }
}
