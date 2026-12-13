#if DEBUG
import Foundation
import ReaderDomain
import UIKit

/// Only an explicit UI-test UUID selects a fresh temporary library. Never opens/removes the user's library.
enum ReadingUITestFixture {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["YUEJING_UI_TEST_SESSION"] != nil }

    #if targetEnvironment(simulator)
    // Supply only the storage domain, never the appearance. ContentView still owns its default.
    @MainActor static let appearanceDefaults: UserDefaults? = {
        let env = ProcessInfo.processInfo.environment
        guard env["YUEJING_UI_TEST_V1"] == "appearance" else { return nil }
        guard let raw = env["YUEJING_UI_TEST_SESSION"], let id = UUID(uuidString: raw),
              let defaults = UserDefaults(suiteName: "dev.yuejing.uitest.\(id.uuidString)") else {
            preconditionFailure("Missing isolated UI-test defaults")
        }
        let key = AppAppearance.storageKey
        if env["YUEJING_UI_TEST_REOPEN"] == "1" {
            precondition(defaults.string(forKey: key) == "mist", "Manual selection was not persisted")
        } else {
            precondition(defaults.object(forKey: key) == nil, "Appearance fixture must start without a key")
        }
        return defaults
    }()
    #endif

    static func makeService() async throws -> LibraryService {
        guard let raw = ProcessInfo.processInfo.environment["YUEJING_UI_TEST_SESSION"],
              let session = UUID(uuidString: raw) else { throw FixtureError.invalidSession }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("YueJing-UI-Fixtures", isDirectory: true)
            .appendingPathComponent(session.uuidString, isDirectory: true)
        let inputs = root.appendingPathComponent("SyntheticInputs", isDirectory: true)
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        let service = LibraryService(store: try LibraryStore(root: root.appendingPathComponent("Managed", isDirectory: true)))
        let longText = (1...40).map { chapter in
            "第\(chapter)章 UI_CHAPTER_\(chapter)\n" + (1...24).map { line in
                "UI_A_C\(chapter)_L\(line) 合成界面测试文本，用于阅读、滚动与位置恢复。\n"
            }.joined()
        }.joined(separator: "\n") + "UI-END-A\n"
        let shortText = "第一章 UI_SHORT_B\n合成短文，用于验证正文末行。\nUI-END-B\n"
        for (name, text) in [("UITest-Long-A", longText), ("UITest-Short-B", shortText)] {
            let source = inputs.appendingPathComponent(name).appendingPathExtension("txt")
            try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: source, options: .atomic)
            let result = try await service.prepareReadingImport(url: source, ticket: UUID(), budget: ReaderStoragePolicy.budget())
            guard case .completed = result else { throw FixtureError.unexpectedEncodingChoice }
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "savedBookmark",
           ProcessInfo.processInfo.environment["YUEJING_UI_TEST_REOPEN"] != "1" {
            // Exercise deletion without relying on the add/rename UI or any prior test.
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                throw FixtureError.missingBook
            }
            let reader = try await service.openReader(id: book.id, budget: ReaderStoragePolicy.budget())
            do {
                let anchor = ReadingAnchor(bookID: book.id, versionID: book.versionID,
                                           rawByteOffset: reader.source.metadata.bomByteCount)
                _ = try await reader.addBookmark(at: anchor, name: "预存短文", request: BookmarkRequest())
            } catch {
                try? await reader.close()
                throw error
            }
            try await reader.close()
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "imagePreview" {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else { throw FixtureError.missingBook }
            let scene = try await service.startStory(book: book, roleKind: .original, roleName: "合成画师", premise: "", profile: nil, customOpening: "窗边。\n[img: fixture-window]")
            await MainActor.run {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 80)).image { ctx in
                    UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 80))
                }
                let prompt = StoryImageStylePreset.composePrompt(base: "fixture-window", style: StoryImageStyleStore.selectedPreset())
                StoryGeneratedImageGalleryStore.shared.seedPreviewFixture(sessionID: scene.id, prompt: prompt, image: image)
            }
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "seedStoryPair" {
            let books = try await service.store.books()
            guard let book = books.first(where: { $0.title == "UITest-Short-B" }) else { throw FixtureError.missingBook }
            for role in ["合成甲", "合成乙"] {
                _ = try await service.startStory(book: book, roleKind: .original, roleName: role, premise: "")
            }
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "folioDraft" {
            let url = inputs.appendingPathComponent("UITest-Folio.txt")
            let excerpt = "我叫青禾。我听阿宁说，钥匙在桌上。"
            try (Data([0xEF, 0xBB, 0xBF]) + Data(excerpt.utf8)).write(to: url, options: .atomic)
            let result = try await service.prepareReadingImport(url: url, ticket: UUID(), budget: ReaderStoragePolicy.budget())
            guard case .completed(let receipt) = result else { throw FixtureError.unexpectedEncodingChoice }
            _ = try await service.startStory(book: receipt.book, roleKind: .canon, roleName: "青禾", premise: "")
        }
        #endif
        return service
    }

    private enum FixtureError: Error { case invalidSession, unexpectedEncodingChoice, missingBook }
}
#endif
