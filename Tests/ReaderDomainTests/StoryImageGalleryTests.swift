import Foundation
import Testing
@testable import ReaderDomain

struct StoryImageGalleryTests {
    private typealias Archive = StoryImageGalleryArchive
    private typealias Scene = StoryIllustrationScene
    private typealias Source = StoryIllustrationSource

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func scene(_ sequence: Int, narration: String = "第一章 山行\n灯影", slot: String = "0-text-1") -> Scene {
        let turn = StoryTurn(id: UUID(), sequence: sequence, action: "看", narration: narration)
        return Scene(source: Source(turn: turn), slot: slot, originalPrompt: "灯")
    }

    @discardableResult
    private func append(_ prompt: String, to session: UUID, at scene: Scene, in root: URL,
                        previous: UUID? = nil) throws -> StoryImageGalleryRecord {
        let records = try Archive.append(sessionID: session, scene: scene, prompt: prompt,
                                         basePrompt: "base \(prompt)", styleID: "ink",
                                         image: Data(prompt.utf8), previousID: previous, root: root)
        return try #require(records.first)
    }

    @Test func imageVersionsPreserveBytesAndRestoreChoiceOnReopen() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID(), location = scene(1)
        let first = try append("first", to: session, at: location, in: root)
        let second = try append("second", to: session, at: location, in: root, previous: first.id)
        #expect(first.id != second.id && first.fileName != second.fileName)
        #expect(second.previousImageID == first.id)
        #expect(second.basePrompt == "base second" && second.styleID == "ink")
        let firstURL = try Archive.imageURL(for: first, root: root)
        let secondURL = try Archive.imageURL(for: second, root: root)
        let records = try Archive.records(sessionID: session, root: root)
        #expect(records.filter(\.isSelected).map(\.id) == [second.id])
        _ = try Archive.select(first.id, sessionID: session, root: root)
        let reopened = try Archive.records(sessionID: session, root: root)
        #expect(reopened.map(\.id) == [second.id, first.id])
        #expect(reopened.filter(\.isSelected).map(\.id) == [first.id])
        #expect(try Data(contentsOf: firstURL) == Data("first".utf8))
        #expect(try Data(contentsOf: secondURL) == Data("second".utf8))
        #expect(throws: Archive.Failure.self) { try Archive.select(UUID(), sessionID: session, root: root) }
        #expect(try Archive.records(sessionID: session, root: root) == reopened)
    }

    @Test func imageScenesSeparateDuplicatePromptsChaptersAndRewrittenTurns() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID(), location = scene(1)
        let copy = scene(1)
        #expect(copy.source?.turnID != location.source?.turnID)
        #expect(copy.key == location.key)
        #expect(copy.source?.chapterTitle == "第一章 山行")
        let headings = Source.chapterTitles(for: [
            .text("第一章 山行\n灯影"), .imagePrompt("灯"), .imagePrompt("灯"),
            .text("\n第二章 江上\n摇舟"), .imagePrompt("灯")
        ])
        #expect(headings == [1: "第一章 山行", 2: "第一章 山行", 4: "第二章 江上"])
        #expect(copy.source?.atChapter(headings[4]).chapterTitle == "第二章 江上")
        let duplicate = scene(1, slot: "0-text-3")
        let rewritten = scene(1, narration: "第一章 山行\n改写")
        let next = scene(2, narration: "第二章 江上\n灯影")
        #expect(Set([location.key, duplicate.key, rewritten.key, next.key]).count == 4)
        for source in [location, duplicate, rewritten, next] {
            try append("same", to: session, at: source, in: root)
        }
        let other = UUID()
        try append("same", to: other, at: location, in: root)
        let changed = try append("changed", to: session, at: copy, in: root)
        let rows = try Archive.records(sessionID: session, root: root)
        #expect(rows.count == 5 && rows.filter(\.isSelected).count == 4)
        #expect(rows.first(where: { $0.isSelected && $0.scene?.key == location.key })?.id == changed.id)
        #expect(rows.first(where: { $0.scene?.key == next.key })?.scene?.source?.chapterTitle == "第二章 江上")
        #expect(try Archive.records(sessionID: other, root: root).map(\.prompt) == ["same"])
    }

    @Test func imageForkCopiesOnlyLocatedPrefixWithIndependentSelectionsAndProvenance() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = UUID(), child = UUID(), nested = UUID()
        let opening = Scene(source: Source(opening: "开场"), slot: "a", originalPrompt: "start")
        let unknown = Scene(source: nil, slot: "b", originalPrompt: "unknown")
        let location = scene(1)
        try append("unknown", to: parent, at: unknown, in: root)
        try append("start", to: parent, at: opening, in: root)
        let old = try append("old", to: parent, at: location, in: root)
        let fresh = try append("new", to: parent, at: location, in: root, previous: old.id)
        try append("future", to: parent, at: scene(2), in: root)
        try Archive.fork(from: parent, to: child, through: 1, root: root)
        let cloned = try Archive.records(sessionID: child, root: root)
        #expect(cloned.map(\.prompt) == ["new", "old", "start"])
        let inherited = try #require(cloned.first(where: { $0.sourceImageID == old.id }))
        let current = try #require(cloned.first(where: { $0.sourceImageID == fresh.id }))
        #expect(inherited.id != old.id && inherited.sessionID == child)
        #expect(current.previousImageID == inherited.id && current.isSelected)
        #expect(current.scene?.key == scene(1).key)
        #expect(throws: Archive.Failure.self) { try Archive.fork(from: parent, to: child, through: 1, root: root) }
        _ = try Archive.select(inherited.id, sessionID: child, root: root)
        let originals = try Archive.records(sessionID: parent, root: root)
        #expect(originals.first(where: { $0.id == fresh.id })?.isSelected == true)
        try Archive.fork(from: child, to: nested, through: 1, root: root)
        try Archive.clear(sessionID: parent, root: root)
        try Archive.clear(sessionID: child, root: root)
        #expect(Archive.isDeleted(sessionID: parent, root: root))
        #expect(throws: Archive.Failure.self) { try append("late", to: parent, at: location, in: root) }
        #expect(try Archive.records(sessionID: parent, root: root).isEmpty)
        let descendant = try Archive.records(sessionID: nested, root: root)
        let chosen = try #require(descendant.first(where: { $0.isSelected && $0.scene?.key == location.key }))
        #expect(chosen.sourceImageID == old.id && chosen.sourceSessionID == parent && chosen.inheritedFrom == child)
        #expect(try Data(contentsOf: Archive.imageURL(for: chosen, root: root)) == Data("old".utf8))
    }

    @Test func imageForkRemapsOnlyRetainedRepliesIncludingEarlierSwipesAndAllVersions() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = UUID(), child = UUID(), grandchild = UUID()
        let original = scene(2, narration: "第二章 舟\n灯")
        let alternate = scene(2, narration: "第二章 舟\n月")
        let other = scene(4, narration: "第四章 雨\n伞")
        try append("intact", to: parent, at: scene(1), in: root)
        let v1 = try append("v1", to: parent, at: original, in: root)
        let v2 = try append("v2", to: parent, at: original, in: root, previous: v1.id)
        try append("swipe", to: parent, at: alternate, in: root)
        try append("removed", to: parent, at: scene(3), in: root)
        try append("other", to: parent, at: other, in: root)
        let untouched = try Archive.records(sessionID: parent, root: root)
        let sourceURL = root.appendingPathComponent(parent.uuidString).appendingPathComponent("index.json")
        let before = try Data(contentsOf: sourceURL)
        try Archive.fork(from: parent, to: child, through: 1, remapped: [2: 5, 4: 2], root: root)
        let rows = try Archive.records(sessionID: child, root: root)
        #expect(rows.map(\.prompt) == ["other", "swipe", "v2", "v1", "intact"])
        #expect(rows.compactMap { $0.scene?.source?.sequence } == [2, 5, 5, 5, 1])
        #expect(rows.compactMap(\.sourceSequence) == [4, 2, 2, 2, 1])
        let inline = scene(5, narration: "第二章 舟\n灯")
        let versions = rows.filter { $0.scene?.key == inline.key }
        let selectedVersion = versions.first(where: \.isSelected)
        let latest = try #require(selectedVersion)
        let previous = try #require(versions.first(where: { !$0.isSelected }))
        #expect(latest.sourceImageID == v2.id && latest.previousImageID == previous.id)
        #expect(latest.scene?.source?.turnID == original.source?.turnID)
        #expect(latest.scene?.source?.chapterTitle == "第二章 舟")
        let swipe = scene(5, narration: "第二章 舟\n月")
        #expect(rows.first { $0.scene?.key == swipe.key }?.prompt == "swipe")
        _ = try Archive.select(previous.id, sessionID: child, root: root)
        try Archive.fork(from: child, to: grandchild, through: 1, remapped: [5: 3], root: root)
        let copies = try Archive.records(sessionID: grandchild, root: root)
        let selected = try #require(copies.first { $0.isSelected && $0.sourceImageID == v1.id })
        #expect(selected.sourceSequence == 2 && selected.scene?.source?.sequence == 3)
        #expect(selected.sourceSessionID == parent && selected.inheritedFrom == child)
        #expect(try Archive.records(sessionID: parent, root: root) == untouched)
        #expect(try Data(contentsOf: sourceURL) == before)
        #expect(try Data(contentsOf: Archive.imageURL(for: v1, root: root)) == Data("v1".utf8))
    }

    @Test func imageForkRejectsConflictingMapsAndRemovesStagingOnMissingSourceFile() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = UUID(), child = UUID()
        let missing = try append("missing", to: parent, at: scene(2), in: root)
        let retained = try append("safe", to: parent, at: scene(3), in: root)
        for invalid in [[1: 3], [3: 1], [2: 4, 3: 4]] {
            #expect(throws: Archive.Failure.self) {
                try Archive.fork(from: parent, to: child, through: 1, remapped: invalid, root: root)
            }
        }
        let fm = FileManager.default
        // The synthetic index is still present. The failure occurs after linking "safe".
        try fm.removeItem(at: Archive.imageURL(for: missing, root: root))
        #expect(throws: (any Error).self) {
            try Archive.fork(from: parent, to: child, through: 1, remapped: [2: 3, 3: 2], root: root)
        }
        #expect(try fm.contentsOfDirectory(atPath: root.path) == [parent.uuidString])
        #expect(try Data(contentsOf: Archive.imageURL(for: retained, root: root)) == Data("safe".utf8))
        try Archive.fork(from: parent, to: child, through: 1, remapped: [3: 2], root: root)
        #expect(try Archive.records(sessionID: child, root: root).map(\.prompt) == ["safe"])
    }

    @Test func imageArchiveAdoptsLegacyRecordsOnRedrawAndRejectsEscapingPaths() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = UUID(), id = UUID()
        let folder = root.appendingPathComponent(session.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let index = folder.appendingPathComponent("index.json")
        let file = "\(id.uuidString).jpg"
        let legacy = """
        [{"id":"\(id.uuidString)","fileName":"\(file)","prompt":"legacy","updatedAt":"2026-01-01T00:00:00Z"}]
        """
        try Data(legacy.utf8).write(to: index)
        try Data("bytes".utf8).write(to: folder.appendingPathComponent(file))
        let restored = try #require(try Archive.records(sessionID: session, root: root).first)
        #expect(restored.scene == nil && restored.isSelected && restored.sessionID == session)
        let location = scene(1)
        try append("redraw", to: session, at: location, in: root, previous: id)
        let adopted = try #require(try Archive.records(sessionID: session, root: root).last)
        #expect(adopted.id == id && adopted.scene == location && !adopted.isSelected)
        let external = root.appendingPathComponent("outside.jpg")
        try Data("outside".utf8).write(to: external)
        let poisoned = Data(legacy.replacingOccurrences(of: file, with: "../outside.jpg").utf8)
        try poisoned.write(to: index)
        #expect(throws: Archive.Failure.self) { try Archive.records(sessionID: session, root: root) }
        #expect(throws: Archive.Failure.self) { try append("attempt", to: session, at: location, in: root) }
        #expect(try Data(contentsOf: index) == poisoned)
        try Archive.clear(sessionID: session, root: root)
        #expect(try Data(contentsOf: external) == Data("outside".utf8))
    }
}
