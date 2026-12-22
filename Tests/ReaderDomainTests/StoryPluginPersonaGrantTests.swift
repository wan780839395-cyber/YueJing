import Foundation
import Testing
@testable import ReaderDomain

struct StoryPluginPersonaGrantTests {
    private typealias Grant = StoryPluginPersonaGrant

    private func start(_ service: LibraryService) async throws -> StorySession {
        var cast = StoryCast(playerName: "同名", characterName: "讲者", persona: "第一份")
        cast.personas.append(.init(name: "同名", description: "第二份", usesCharacterProfile: true))
        cast.personas.append(.init(name: "不分享", description: "未选内容"))
        var profile = cast.applying(to: .init())
        profile.background = "档案内容"
        return try await service.startStory(book: nil, roleKind: .original, roleName: "同名",
                                            premise: "独立剧情", profile: profile)
    }

    private func users(_ grant: Grant) throws -> [[String: String]] {
        let projected = try grant.projection()
        let data = Data(projected.utf8)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["users", "active", "grant"])
        let users = try #require(object["users"] as? [[String: String]])
        #expect(object["active"] as? String == users.first?["avatar"])
        return users
    }

    @Test func shareOnlyChosenLocalFieldsAndRejectStaleOrFabricatedAliases() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await start(fixture.service)
        let cast = try #require(session.profile?.cast)
        let ids = Set(cast.personas.prefix(2).map(\.id))
        #expect(Grant(session: session, selecting: []) == nil)
        #expect(Grant(session: session, selecting: [cast.personas[1].id]) == nil)
        #expect(Grant(session: session, selecting: [cast.personaID, UUID()]) == nil)
        let grant = try #require(Grant(session: session, selecting: ids))
        let rows = try users(grant)
        #expect(rows.compactMap { $0["description"] } == ["第一份", "第二份"])
        #expect(rows.allSatisfy { Set($0.keys) == ["avatar", "name", "description"] })
        let json = try grant.projection()
        for secret in [session.id.uuidString, "不分享", "未选内容", "档案内容", "独立剧情", "讲者"] +
            cast.personas.map({ $0.id.uuidString }) {
            #expect(!json.contains(secret))
        }
        let second = try #require(rows.last?["avatar"])
        let fresh = try #require(Grant(session: session, selecting: ids))
        #expect((try? fresh.change(avatar: second, grant: fresh.id.uuidString)) == nil)
        #expect((try? grant.change(avatar: second, grant: fresh.id.uuidString)) == nil)
        #expect((try? grant.change(avatar: cast.personas[2].id.uuidString, grant: grant.id.uuidString)) == nil)
    }

    @Test func reviewedSwitchUsesTheCurrentBranchAndCannotReplayOverAnEdit() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await start(fixture.service)
        let separate = try await start(fixture.service)
        let cast = try #require(session.profile?.cast)
        let grant = try #require(Grant(session: session, selecting: Set(cast.personas.prefix(2).map(\.id))))
        try await grant.validate(in: fixture.service)
        let rows = try users(grant)
        let next = try #require(rows.last?["avatar"])
        let change = try grant.change(avatar: next, grant: grant.id.uuidString)
        #expect(change.position == 2 && change.target.id == cast.personas[1].id)
        var expected = cast
        expected.personaID = cast.personas[1].id
        #expect(expected == change.cast)
        let saved = try await fixture.service.updateStoryCast(change.cast, expected: grant.expected)
        #expect(saved.profile?.cast == expected && saved.personaText.contains("第二份"))
        #expect(try await fixture.store.storyCastSnapshot(separate.id) == separate)
        await #expect(throws: StoryPluginPersonaGrant.Failure.self) { try await grant.validate(in: fixture.service) }
        await #expect(throws: StoryTurnError.self) {
            _ = try await fixture.service.updateStoryCast(cast, expected: grant.expected)
        }
        #expect(try await fixture.store.storyCastSnapshot(session.id) == saved)
    }

    @Test func personaAndPlayerNameImportsRemainLive() {
        let text = #"""
        import{user_avatar as $active,getUserAvatars,setUserAvatar}from"/scripts/personas.js";
        import{name1,user_avatar as current}from"/script.js";
        """#
        let rewritten = StoryTavernRemoteInstaller.rewriteHostImports(in: text)
        #expect(rewritten.contains("let $active = window.__stPersonaModule.user_avatar;"))
        #expect(rewritten.contains("window.__yjWatchHostValue?.('user_avatar',()=>{$active = window.__stPersonaModule.user_avatar;});"))
        #expect(rewritten.contains("window.__yjWatchHostValue?.('user_avatar',()=>{current = window.__stScriptModule.user_avatar;});"))
        #expect(rewritten.contains("window.__yjWatchHostValue?.('name1',()=>{name1 = window.__stScriptModule.name1;});"))
    }
}
