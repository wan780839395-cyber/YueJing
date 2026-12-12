import Foundation
import ImageIO
import Testing
@testable import ReaderDomain

struct StoryPluginGalleryImageTests {
    private typealias Proposal = StoryPluginGalleryImage
    private typealias Archive = StoryImageGalleryArchive

    @Test func reviewThumbnailLeavesOriginalAndMetadataIntact() async throws {
        let carrier = try EPUBTestSupport.pngData(width: 96, height: 48)
        let bytes = try StoryCharacterCardPNG.embedding(Data(#"{"name":"fixture"}"#.utf8), version: "V3", in: carrier)
        let proposal = try await Proposal.prepare(base64: bytes.base64EncodedString(), format: "PNG", previewPixels: 24)
        #expect(proposal.bytes == bytes && proposal.mime == "image/png")
        #expect(proposal.width == 96 && proposal.height == 48 && proposal.frames == 1)
        let source = try #require(CGImageSourceCreateWithData(proposal.previewPNG as CFData, nil))
        let preview = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(preview.width == 24 && preview.height == 12)
        #expect(proposal.scene.source == nil && proposal.scene.originalPrompt.isEmpty)
    }

    @Test func mismatchedFormatCorruptPayloadAndActiveContentCannotReachReview() async throws {
        let good = try EPUBTestSupport.pngData()
        var bad = good
        bad[bad.count - 1] ^= 1
        let rejected = [
            ("", "png"), ("%%%=", "png"), (Data("<script>inert</script>".utf8).base64EncodedString(), "png"),
            (good.base64EncodedString(), "jpg"), (good.base64EncodedString(), "webp"),
            (good.base64EncodedString(), "gif"), (good.base64EncodedString(), "svg"),
            (bad.base64EncodedString(), "png"), (Data(good.dropLast()).base64EncodedString(), "png")
        ]
        for (base64, format) in rejected {
            await #expect(throws: StoryPluginGalleryImage.Failure.self) {
                try await Proposal.prepare(base64: base64, format: format, previewPixels: 48)
            }
        }
    }

    @Test func detachedCopiesSurviveReopenAndNeverAttachToAnotherSceneOrFork() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let root = f.root.appendingPathComponent("gallery")
        let session = UUID(), branch = UUID()
        let original = try EPUBTestSupport.pngData(width: 40, height: 20)
        let bytes = try EPUBTestSupport.pngData(width: 24, height: 16)
        let scene = StoryIllustrationScene(source: .init(opening: "start"), slot: "0", originalPrompt: Proposal.label)
        let previous = try Archive.append(sessionID: session, scene: scene, prompt: Proposal.label, basePrompt: "prompt",
                                          styleID: "regular", image: original, root: root)
        let prior = try #require(previous.first)
        for _ in 0..<2 {
            let proposal = try await Proposal.prepare(base64: bytes.base64EncodedString(), format: "png", previewPixels: 24)
            _ = try Archive.append(sessionID: session, scene: proposal.scene, prompt: Proposal.label, basePrompt: "",
                                   styleID: Proposal.styleID, image: proposal.bytes, root: root)
        }
        let reopened = try Archive.records(sessionID: session, root: root)
        let copies = reopened.filter(\.isPluginImageCopy)
        #expect(reopened.count == 3 && copies.count == 2 && reopened.allSatisfy(\.isSelected))
        #expect(Set(copies.compactMap { $0.scene?.key }).count == 2)
        #expect(copies.allSatisfy { $0.scene?.source == nil && $0.previousImageID == nil && $0.basePrompt == "" })
        for image in copies {
            let url = try Archive.imageURL(for: image, root: root)
            #expect(try Data(contentsOf: url) == bytes)
        }
        let oldURL = try Archive.imageURL(for: prior, root: root)
        #expect(try Data(contentsOf: oldURL) == original)
        try Archive.fork(from: session, to: branch, through: 0, root: root)
        let inherited = try Archive.records(sessionID: branch, root: root)
        #expect(inherited.count == 1 && inherited.first?.sourceImageID == prior.id)
        try Archive.clear(sessionID: session, root: root)
        #expect(throws: StoryImageGalleryArchive.Failure.deletedSession) {
            try Archive.append(sessionID: session, scene: scene, prompt: "", basePrompt: "",
                               styleID: Proposal.styleID, image: bytes, root: root)
        }
    }

    @Test func aReassignedOrDeletedBranchInvalidatesPendingReview() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "玩家", characterName: "同名")
        cast.add(.init(name: "同名"))
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "玩家", premise: "",
                                                     profile: cast.applying(to: .init()))
        try await Proposal.checkScope(session, using: f.service)
        var changed = StoryCast(session: session)
        changed.speakerID = changed.members[1].id
        let saved = try await f.service.updateStoryCast(changed, expected: session)
        await #expect(throws: StoryPluginGalleryImage.Failure.stale) {
            try await Proposal.checkScope(session, using: f.service)
        }
        try await f.store.deleteStorySession(id: saved.id)
        await #expect(throws: StoryTurnError.unavailableSession) {
            try await Proposal.checkScope(saved, using: f.service)
        }
    }
}
