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
        guard let mode = env["YUEJING_UI_TEST_V1"], ["handDeck", "legacyHand"].contains(mode), let raw = env["YUEJING_UI_TEST_SESSION"] else { return false }
        return UUID(uuidString: raw) != nil
    }()

    // Isolate fixture preferences. ContentView still owns the initial appearance.
    @MainActor static let appearanceDefaults: UserDefaults? = {
        let env = ProcessInfo.processInfo.environment
        let fixture = env["YUEJING_UI_TEST_V1"]
        guard fixture == "appearance" || fixture == "inlineChoice" || fixture == "mixedPanels" || fixture == "orbDrag"
                || fixture == "presetConsent"
                || StoryTurnUITestFixture.requested else { return nil }
        guard let raw = env["YUEJING_UI_TEST_SESSION"], let id = UUID(uuidString: raw),
              let defaults = UserDefaults(suiteName: "dev.yuejing.uitest.\(id.uuidString)") else {
            preconditionFailure("Missing isolated UI-test defaults")
        }
        if StoryTurnUITestFixture.requested {
            defaults.set(false, forKey: StoryFateDiceSettings.enabledKey)
            return defaults
        }
        // Exercise the player's fresh defaults, isolated from other launches.
        if fixture == "mixedPanels" || fixture == "presetConsent" { return defaults }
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
        let presetFixture = ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"]
        if presetFixture == "presetTimeline" || presetFixture == "presetConsent",
           ProcessInfo.processInfo.environment["YUEJING_UI_TEST_REOPEN"] != "1" {
            let ids = (0..<32).map { "beacon-\($0)" }
            var prompts: [[String: Any]] = ids.enumerated().map { index, id in
                ["identifier": id, "name": "灯塔规则\(index)", "role": "system",
                 "content": "第\(index)处航标\n" + String(repeating: "沿岸的船只按航标行进。", count: index % 4 + 1)]
            }
            prompts.append(["identifier": "chatHistory", "marker": true])
            let order = (ids + ["chatHistory"]).map { ["identifier": $0, "enabled": true] as [String: Any] }
            let group: [String: Any] = ["character_id": 100001, "order": order]
            var document: [String: Any] = ["name": "沿岸合成预设", "prompts": prompts, "prompt_order": [group]]
            if presetFixture == "presetConsent" {
                let rule: [String: Any] = ["scriptName": "航标", "findRegex": "/beacon/g", "replaceString": "灯塔",
                                           "placement": [2], "markdownOnly": true]
                document["extensions"] = ["regex_scripts": [rule]]
            }
            let source = inputs.appendingPathComponent("beacons.json")
            try JSONSerialization.data(withJSONObject: document).write(to: source)
            _ = try await service.importStoryPreset(from: source)
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "pluginSettings" {
            try seedSettingsPlugin(session)
            if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_REOPEN"] != "1" {
                guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                    throw FixtureError.missingBook
                }
                _ = try await service.startStory(book: book, roleKind: .original, roleName: "合成旅人",
                    premise: "", profile: nil, customOpening: "小舟停在岸边。")
            }
        }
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
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "imageEvidence" {
            try await seedCinemaEvidence(in: service)
        }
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
            let visitors: [StoryCharacterVisualSheet]
            if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "legacyHand" {
                // Two unclassified people keep the scope choice meaningful even after pinning one.
                visitors = try JSONDecoder().decode([StoryCharacterVisualSheet].self,
                    from: Data(#"[{"name":"桥边旧识"},{"name":"驿站掌柜"}]"#.utf8))
            } else {
                var companion = StoryCharacterVisualSheet(name: "留白访客")
                companion.dossier.presence = .present
                companion.dossier.companionship = .travelling
                visitors = [companion]
            }
            var departed = StoryCharacterVisualSheet(name: "灯前旧友", aliases: ["Lantern"])
            departed.dossier.life = .deceased
            departed.dossier.isPinned = true
            var secret = StoryCharacterVisualSheet(name: "未曾登场", aliases: ["LanternSecret"])
            secret.dossier.isKnown = false
            secret.dossier.isPinned = true
            StoryCharacterVisualStore.save([player] + visitors + [departed, secret], sessionID: scene.id)
        }
        if ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == "mixedPanels" {
            guard let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
                throw FixtureError.missingBook
            }
            let opening = """
            她说<span role="button" aria-expanded="false" tabindex="0" title="查看心语" style="color:transparent;background:currentColor;padding:10px;">再等潮落</span>，点亮了灯。
            <details><summary><span>港口<span>行记</span></span></summary>帆影归来</details>
            <div id="lamps"></div>
            <script>
            const lamp = document.createElement('button');
            let count = 0;
            lamp.textContent = '点灯 0 次';
            lamp.style.minHeight = '48px';
            lamp.addEventListener('click', () => { lamp.textContent = '点灯 ' + (++count) + ' 次'; });
            document.getElementById('lamps').appendChild(lamp);
            </script>
            """
            _ = try await service.startStory(book: book, roleKind: .original, roleName: "合成看潮人",
                                              premise: "", profile: nil, customOpening: opening)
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
            <button type="button" onclick="toggleOptions(this)">暂停选项</button>
            <script>
            function toggleOptions(control) {
              const region = document.querySelector('.option-region');
              region.hidden = !region.hidden;
              control.textContent = region.hidden ? '恢复选项' : '暂停选项';
            }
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
            <choices>1. 先在岸上等等</choices>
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

    #if targetEnvironment(simulator)
    /// Supply only an installation. The actual form, events, save callbacks
    /// and reload of the next document all belong to the production host.
    private static func seedSettingsPlugin(_ session: UUID) throws {
        let suite = "dev.yuejing.panel.\(session.uuidString)"
        guard let isolated = UserDefaults(suiteName: suite) else { throw FixtureError.invalidSession }
        defer { isolated.removePersistentDomain(forName: suite) }
        let plugin = StoryDeclarativePluginSpec(id: "yj-settings-wren", name: "苇岸", enabled: true,
            tools: [], rules: [], scriptSource: #"""
            const root=document.createElement('section');
            root.dataset.pluginId='yj-settings-wren';
            root.innerHTML='<div role="tablist"><button role="tab" aria-selected="true" aria-controls="shore">近岸</button>'+
              '<button role="tab" aria-selected="false" aria-controls="isle">小岛</button></div>'+
              '<div id="shore" role="tabpanel"><label>显示岸灯<input type="checkbox"></label><label>本页波纹<input type="checkbox"></label></div>'+
              '<div id="isle" role="tabpanel" hidden><label>显示远帆<input type="checkbox"></label></div>';
            const [lamp,wave,sail]=root.querySelectorAll('input');
            for(const tab of root.querySelectorAll('[role=tab]'))tab.onclick=()=>{
              for(const other of root.querySelectorAll('[role=tab]'))other.setAttribute('aria-selected',String(tab===other));
              for(const pane of root.querySelectorAll('[role=tabpanel]'))pane.hidden=pane.id!==tab.getAttribute('aria-controls');
            };
            const ctx=window.SillyTavern.getContext();
            sail.checked=ctx.extensionSettings.wrenSail===true;
            sail.onchange=()=>{ctx.extensionSettings.wrenSail=sail.checked;ctx.saveSettingsDebounced();};
            lamp.checked=ctx.extensionSettings.wrenLamp===true;
            lamp.onchange=()=>{ctx.extensionSettings.wrenLamp=lamp.checked;ctx.saveSettingsDebounced();};
            wave.onchange=()=>window.localStorage.setItem('panelVisits','1');
            let attempts=0;
            ctx.registerExtensionSettings('yj-settings-wren',{fields:[{
              id:'shoreNote',type:'text',label:'沿岸留言',value:ctx.extensionSettings.shoreNote ?? '',
              async onChange(value) {
                wave.title='留言提交 '+(++attempts)+' 次';
                if(attempts===1)return false;
                await new Promise(resolve=>setTimeout(resolve,0));
                if(attempts===2)throw new Error('synthetic rejection');
                this.value=value;
                ctx.extensionSettings.shoreNote=value;
                ctx.saveSettingsDebounced();
              }
            }]});
            document.getElementById('extensions_settings2').appendChild(root);
            const menu=document.getElementById('extensionsMenu');
            if(menu) {
              const entry=document.createElement('button');
              let visits=0;
              entry.type='button';
              entry.dataset.pluginId=root.dataset.pluginId;
              entry.textContent='鸣钟 0 次';
              entry.onclick=()=>{entry.textContent='鸣钟 '+(++visits)+' 次';};
              menu.append(entry);
            }
            """#)
        guard StoryDeclarativePluginStorage.saveAll([plugin], defaults: isolated) else { throw FixtureError.invalidSession }
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in [StoryDeclarativePluginStorage.defaultsKey, StoryDeclarativePluginStorage.hasScriptMapKey] {
            arguments[key] = isolated.object(forKey: key)
        }
        arguments[StoryPluginBridgeSettings.allowExternalNetworkKey] = false
        arguments["story.globalPresetDisabled"] = true
        // XCTest may already have supplied a volatile argument domain. Keep
        // its language and launch flags when installing this process's copy.
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// Exercise the actual selector and submission builder with a local response.
    /// This branch is never used by the legacy, receipt-free image fixture.
    private static func seedCinemaEvidence(in service: LibraryService) async throws {
        guard StoryInlineImageGuidance.mode() == .directImage, StoryCinemaScope.load() == .scene,
              !StoryImageRuntimeSettings.autoGenerateEnabled(),
              let url = URL(string: "https://fixture.invalid/v1/images/generations"),
              let book = try await service.store.books().first(where: { $0.title == "UITest-Short-B" }) else {
            throw FixtureError.invalidSession
        }
        let instant = "“且慢！”"
        let opening = "山门外，旅人穿着青衫。\n\(instant)"
        let session = try await service.startStory(book: book, roleKind: .original, roleName: "合成场记", premise: "",
                                                   customOpening: opening)
        let display = StoryCinemaDisplay(sessionID: session.id, pipeline: .init(), turns: [])
        let result = try await StoryIllustrationDirector.runForProse(opening, session: session, service: service, display: display)
        guard result.prompts == [instant] else { throw FixtureError.invalidSession }
        let saved = try await service.updateStoryOpening(sessionID: session.id, customOpening: result.text)
        guard let text = saved.customOpening?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw FixtureError.invalidSession
        }
        let scene = StoryIllustrationScene(source: .init(opening: text), slot: "0-text-1",
                                           originalPrompt: instant, imageIndex: 0, promptCount: 1)
        let style = StoryImageStylePreset.builtInPresets[0]
        let render = try await StoryCinemaShot.render(sessionID: session.id, scene: scene, base: instant, style: style,
            genre: .general, retake: .init(textOnly: true), configuration: .init(endpoint: url, model: "fixture"),
            automatic: false, store: service.store, display: .init(sessionID: session.id, pipeline: .init(), turns: []),
            fetch: { request in
                guard request.url == url, request.value(forHTTPHeaderField: "Authorization") == nil,
                      let bytes = request.httpBody, let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let prompt = json["prompt"] as? String, prompt.contains("旅人穿着青衫") && prompt.contains(instant)
                else { throw FixtureError.invalidSession }
                return Data(#"{"data":[{"b64_json":"AP8B"}]}"#.utf8)
            })
        guard render.take.evidence?.excerpt(in: render.prompt)?.contains("青衫") == true else {
            throw FixtureError.invalidSession
        }
        await MainActor.run {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 94)).image { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 94))
            }
            StoryGeneratedImageGalleryStore.shared.seedPreviewFixture(sessionID: session.id, prompt: render.prompt,
                image: image, scene: scene, take: render.take, styleID: style.id)
        }
    }
    #endif

    private enum FixtureError: Error { case invalidSession, unexpectedEncodingChoice, missingBook }
}
#endif
