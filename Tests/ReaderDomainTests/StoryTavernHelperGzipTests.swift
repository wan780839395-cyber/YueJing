import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernHelperGzipTests {
    private typealias Gzip = StoryTavernHelperGzip
    // A synthetic, single gzip member. The fixture never executes as code.
    private let literal = "H4sIAAAAAAAACguuzCvJSC3JTFZIr8osAACnuNSODgAAAA=="
    private var source: String { "DecompressionStream('gzip'); '\(literal)'" }

    @Test func bridgeAdmitsOnlyACompleteEmbeddedMember() async throws {
        for quote in ["'", "\"", "\u{60}"] {
            let body = "/* 前缀 */ DecompressionStream('gzip'); \(quote)\(literal)\(quote);"
            let result = await Gzip.unpackEmbedded(literal, in: body)
            #expect(result == Data("Synthetic gzip".utf8).base64EncodedString())
        }
        let gzip = try #require(Data(base64Encoded: literal))
        var damaged = gzip
        damaged[damaged.count - 8] ^= 1
        for bytes in [damaged, gzip + gzip, Data(gzip.dropLast()), gzip + Data([0])] {
            let encoded = bytes.base64EncodedString()
            let body = "DecompressionStream('gzip'); '\(encoded)'"
            #expect(await Gzip.unpackEmbedded(encoded, in: body) == nil)
        }
        for body in ["'\(literal)'", "DecompressionStream('gzip'); \(literal)",
                     "DecompressionStream('gzip'); 'x\(literal)'", "DecompressionStream('gzip'); '\(literal) '",
                     "DecompressionStream('gzip'); 'H4sI' + '\(literal.dropFirst(4))'"] {
            #expect(await Gzip.unpackEmbedded(literal, in: body) == nil)
        }
    }

    private func start(_ service: LibraryService) async throws -> StorySession {
        var fields = StoryCastMember(name: "同名").card
        fields.sourceID = "original"
        fields.helperScripts = [.init(id: "helper", name: "helper", content: "  \(source)\n",
                                      enabled: true, helperScriptJSON: #"{"id":"helper"}"#)]
        fields.helperScriptsAllowed = true
        var cast = StoryCast(playerName: "玩家")
        cast.add(.init(card: fields))
        cast.add(.init(card: fields))
        return try await service.startStory(book: nil, roleKind: .original, roleName: "玩家", premise: "",
                                            profile: cast.applying(to: .init()))
    }

    @Test func temporarySpeakerMustStillHaveTheSameScriptsAndLiveGrant() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await start(fixture.service)
        var cast = try #require(session.profile?.cast)
        let selected = try #require(session.selectingGroupMember(cast.members[1].id))
        let grant = try #require(Gzip.CardAccess(session: selected, scriptID: "helper", original: source))
        #expect(await grant.permitted(using: fixture.service))
        #expect(Gzip.CardAccess(session: selected, scriptID: "other", original: source) == nil)
        #expect(Gzip.CardAccess(session: selected, scriptID: "helper", original: source + "x") == nil)
        var other = selected
        other.isNarratorGeneration = true
        #expect(Gzip.CardAccess(session: other, scriptID: "helper", original: source) == nil)
        let peer = try await start(fixture.service)
        #expect(!grant.permits(peer))
        cast.members[1].card.mutedScriptIDs = ["helper"]
        let muted = try await fixture.service.updateStoryCast(cast, expected: session)
        #expect(await grant.permitted(using: fixture.service) == false)
        #expect(muted.speakerCard?.enabledHelperScripts.count == 1)
    }

    @Test func historicalSpeakerMayDifferButCannotRecoverRemovedAuthorization() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await start(fixture.service)
        let ordinary = try #require(Gzip.CardAccess(session: session, scriptID: "helper", original: source))
        let historical = try #require(Gzip.CardAccess(session: session, scriptID: "helper", original: source,
                                                     rewinding: true))
        let cast = try #require(session.profile?.cast)
        var live = session
        live.profile?.cast?.speakerID = cast.members[1].id
        #expect(!ordinary.permits(live) && historical.permits(live))
        live.profile?.cast?.members[0].card.sourceID = "replacement"
        live.profile?.cast?.members[0].card.helperScriptsAllowed = true
        #expect(!historical.permits(live))
        live = session
        live.profile?.cast?.members[0].card.helperScripts?[0].helperScriptJSON = #"{"id":"helper","data":{"n":1}}"#
        live.profile?.cast?.members[0].card.helperScriptsAllowed = true
        #expect(!historical.permits(live))
        live = session
        live.profile?.cast?.members.removeFirst()
        #expect(!historical.permits(live))
    }

    @Test func pluginMatchIsReadOnlyAndRejectsChangedInstallations() throws {
        typealias Store = StoryDeclarativePluginStorage
        let fixture = try EPUBLibraryFixture()
        let suite = "helper-gzip-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            fixture.remove()
        }
        let scripts = fixture.root.appendingPathComponent("scripts")
        let bundles = fixture.root.appendingPathComponent("bundles")
        let meta = #"{"id":"same","enabled":false}"#
        let bundle = StoryPluginBundleStorage.Bundle(pluginID: "same", helperScriptJSON: meta)
        let spec = StoryDeclarativePluginSpec(id: "same", name: "test", enabled: true, tools: [], rules: [],
                                              scriptSource: "  \(source)\n")
        func matches(_ script: String, metadata: String) -> Bool {
            Store.matchesEnabledHelper(id: spec.id, mountedSource: script, metadata: metadata,
                                       defaults: defaults, directory: scripts, bundleDirectory: bundles)
        }
        let file = Store.scriptFileURL(forPluginID: spec.id, directory: scripts)
        let legacy = try JSONEncoder().encode([spec])
        defaults.set(legacy, forKey: Store.defaultsKey)
        try StoryPluginBundleStorage.save(bundle, directory: bundles)
        #expect(matches(source, metadata: meta))
        #expect(defaults.data(forKey: Store.defaultsKey) == legacy && !FileManager.default.fileExists(atPath: file.path))
        #expect(Store.saveAll([spec], defaults: defaults, directory: scripts))
        #expect(matches(source, metadata: meta))
        #expect(!matches(source, metadata: "{}") && !matches(source + "x", metadata: meta))
        let package = StoryPluginBundleStorage.Bundle(pluginID: "same", files: ["index.js": Data(source.utf8)],
                                                      helperScriptJSON: meta)
        try StoryPluginBundleStorage.save(package, directory: bundles)
        #expect(!matches(source, metadata: meta))
        try StoryPluginBundleStorage.save(bundle, directory: bundles)
        _ = try Store.change(spec, enabled: false, defaults: defaults, directory: scripts, bundleDirectory: bundles)
        #expect(!matches(source, metadata: meta))
    }
}
