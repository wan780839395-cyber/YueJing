#if DEBUG
import Foundation
import ReaderDomain
import UIKit
#if targetEnvironment(simulator)
import SwiftUI

/// The fixture reads the deck's own environment alongside the mounted library probe.
struct ReadingUITestHandDeckSchemeProbe: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("手牌外观")
            .font(.caption2)
            .padding(3)
            .background(.thinMaterial)
            .accessibilityIdentifier("ui.fixture.handDeck.scheme")
            .accessibilityValue(scheme == .dark ? "dark" : "light")
            .allowsHitTesting(false)
    }
}
#endif

/// Only an explicit UI-test UUID selects a fresh temporary library. Never opens/removes the user's library.
enum ReadingUITestFixture {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["YUEJING_UI_TEST_SESSION"] != nil }

    #if targetEnvironment(simulator)
    static let requestsHandDeck: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard env["YUEJING_UI_TEST_V1"] == "handDeck", let raw = env["YUEJING_UI_TEST_SESSION"] else { return false }
        return UUID(uuidString: raw) != nil
    }()

    // Isolate fixture preferences. ContentView still owns the initial appearance.
    @MainActor static let appearanceDefaults: UserDefaults? = {
        let env = ProcessInfo.processInfo.environment
        let fixture = env["YUEJING_UI_TEST_V1"]
        guard fixture == "appearance" || fixture == "inlineChoice" || fixture == "orbDrag"
                || StoryTurnUITestFixture.requested else { return nil }
        guard let raw = env["YUEJING_UI_TEST_SESSION"], let id = UUID(uuidString: raw),
              let defaults = UserDefaults(suiteName: "dev.yuejing.uitest.\(id.uuidString)") else {
            preconditionFailure("Missing isolated UI-test defaults")
        }
        if StoryTurnUITestFixture.requested {
            defaults.set(false, forKey: StoryFateDiceSettings.enabledKey)
            return defaults
        }
        if fixture == "inlineChoice" {
            defaults.set(true, forKey: StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey)
            defaults.set(true, forKey: StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey)
            return defaults
        }
        if fixture == "orbDrag" {
            defaults.set(false, forKey: "story.floatingOrb.dockRight")
            defaults.set(0.56, forKey: "story.floatingOrb.verticalFraction")
            return defaults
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
        #if targetEnvironment(simulator)
        if StoryTurnUITestFixture.requested {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else { throw FixtureError.missingBook }
            try await StoryTurnUITestFixture.seed(in: service, book: book)
        }
        #endif
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "imagePreview" {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else { throw FixtureError.missingBook }
            let scene = try await service.startStory(book: book, roleKind: .original, roleName: "合成画师", premise: "", profile: nil, customOpening: "窗边。\n[img: fixture-window]")
            await MainActor.run {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 240)).image { ctx in
                    UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 240))
                    UIColor.systemYellow.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 8))
                    UIColor.systemMint.setFill(); ctx.fill(CGRect(x: 0, y: 232, width: 160, height: 8))
                }
                let prompt = StoryImageStylePreset.composePrompt(base: "fixture-window", style: StoryImageStyleStore.selectedPreset())
                StoryGeneratedImageGalleryStore.shared.seedPreviewFixture(sessionID: scene.id, prompt: prompt, image: image)
            }
        }
        if requestsHandDeck {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                throw FixtureError.missingBook
            }
            let scene = try await service.startStory(book: book, roleKind: .original, roleName: "合成旅人", premise: "")
            let portrait = inputs.appendingPathComponent("synthetic-portrait.png")
            let png = await MainActor.run {
                UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320)).pngData { context in
                    UIColor.systemTeal.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
                    UIColor.darkGray.setFill()
                    context.cgContext.fillEllipse(in: CGRect(x: 48, y: 28, width: 144, height: 190))
                    UIColor.systemYellow.setFill()
                    context.cgContext.fillEllipse(in: CGRect(x: 65, y: 62, width: 110, height: 136))
                    UIColor.systemIndigo.setFill()
                    context.cgContext.fillEllipse(in: CGRect(x: 8, y: 194, width: 224, height: 248))
                }
            }
            try png.write(to: portrait, options: .atomic)
            let player = StoryCharacterVisualSheet(name: scene.roleName, isProtagonist: true,
                                                   referenceImagePath: portrait.path)
            var companion = StoryCharacterVisualSheet(name: "留白访客")
            companion.dossier.presence = .present
            companion.dossier.companionship = .travelling
            var departed = StoryCharacterVisualSheet(name: "灯前旧友", aliases: ["Lantern"])
            departed.dossier.life = .deceased
            departed.dossier.isPinned = true
            var secret = StoryCharacterVisualSheet(name: "未曾登场", aliases: ["LanternSecret"])
            secret.dossier.isKnown = false
            secret.dossier.isPinned = true
            StoryCharacterVisualStore.save([player, companion, departed, secret], sessionID: scene.id)
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "inlineChoice" {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                throw FixtureError.missingBook
            }
            // Only the real WebKit bridge supplies the virtual textarea and the reply.
            let opening = """
            <!doctype html>
            <html lang="zh"><head><style>
            button { width: 6em; min-height: 48px; font-size: 16px; }
            </style></head><body>
            <div class="option-region">
              <button type="button" data-title="听潮" value="我停在岸边听潮。" onclick="pick(this)">听潮</button>
              <button type="button" data-title="访灯" value="我沿石阶走向灯塔。" onclick="pick(this)">访灯</button>
            </div>
            <script>
            async function pick(button) {
              const field = document.getElementById('send_textarea');
              field.value = button.value;
              field.dispatchEvent(new Event('input', { bubbles: true }));
              field.dispatchEvent(new Event('change', { bubbles: true }));
              const reply = await getContext().generate();
              if (reply !== button.value) return;
              for (const item of document.querySelectorAll('.option-region button')) {
                item.textContent = (item === button ? '已选' : '') + item.dataset.title;
              }
            }
            </script>
            </body></html>
            """
            _ = try await service.startStory(book: book, roleKind: .original, roleName: "合成守灯人",
                                             premise: "", profile: nil, customOpening: opening)
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "orbDrag" {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                throw FixtureError.missingBook
            }
            _ = try await service.startStory(book: book, roleKind: .original, roleName: "合成渡客",
                                             premise: "", profile: nil, customOpening: "小舟泊在岸边，摆渡人问我要去哪。")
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
