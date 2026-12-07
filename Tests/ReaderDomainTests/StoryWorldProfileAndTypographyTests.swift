import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldProfileAndTypographyTests {
    private typealias Generator = StoryImmersiveOpeningGenerator

    @Test func imageProbeDistinguishesGenerationRouteFromCatalogAndDownload() async throws {
        let endpoint = "https://private-host.invalid/v1/images/generations", model = "gpt-image-1"
        let report = try await StoryModelHealthChecker.check(.image, endpoint: endpoint, model: model, approvedLANEndpoint: nil, probeFetch: { config in
            #expect(config.endpoint.path == "/v1/images/generations")
            throw StoryModelTransportError.http(404)
        }) { _ in Issue.record("试画不应读取目录"); return [] }
        #expect(report.status == .failed && report.headline.contains("标准生图路径未开放（HTTP 404）"))
        #expect(report.detail.contains("Cloudflare Tunnel") && report.detail.contains("/v1/images/*"))
        #expect(!report.detail.contains("private-host"))
        let download = try await StoryModelHealthChecker.check(.image, endpoint: endpoint, model: model, approvedLANEndpoint: nil,
            probeFetch: { _ in throw StoryImageGenerator.ProbeDownloadError.notFound }) { _ in [] }
        #expect(download.headline.contains("下载") && !download.detail.contains("Tunnel"))
        let free = try await StoryModelHealthChecker.check(.image, endpoint: endpoint, model: model, approvedLANEndpoint: nil) { _ in [model] }
        #expect(free.status == .ok && free.detail.contains("试画测试") && free.detail.contains("/v1/images/generations"))
    }

    @Test func worldSignalsSelectSettingSpecificRoleQuestions() {
        let samples: [(String, String, [String], StoryWorldGenre)] = [
            ("", "练气修士初入宗门", [], .xianxia), ("", "", ["地铁上的手机"], .urbanModern),
            ("精灵王国", "", [], .westernFantasy), ("", "联邦星舰配备机甲", [], .scifiCyber),
            ("", "王爷与江湖侠客", [], .wuxiaHistorical), ("", "刑警核对尸检报告", [], .mysterySuspense),
            ("", "天亮了", [], .general)]
        for (title, excerpt, chapters, genre) in samples {
            #expect(Generator.inferWorldGenre(bookTitle: title, excerpt: excerpt, chapterTitles: chapters) == genre)
        }
        for role: StoryRoleKind in [.canon, .original] {
            func content(_ genre: StoryWorldGenre) -> String {
                Generator.adaptiveOfflineQuestions(for: genre, roleKind: role, roleName: "林").flatMap {
                    [$0.dimension ?? "", $0.question, $0.placeholder] + $0.suggestions
                }.joined(separator: "\n")
            }
            let urban = content(.urbanModern), cultivation = content(.xianxia)
            #expect(!urban.contains("境界") && !urban.contains("灵根") && !urban.contains("种族"))
            #expect(urban.contains("职业") && urban.contains("人际"))
            #expect(cultivation.contains("境界") && cultivation.contains("宗门"))
        }
    }

    @Test func questionDraftKeepsSixDimensionsAndGenreFallback() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let draft = try Generator.prepareQuestionsDraft(book: book, excerpt: "灵气汇聚，修士筑基。", chapterTitles: [], roleKind: .canon, roleName: "林", configuration: config)
        let fallback = try await Generator.generateQuestions(draft) { _, _ in "invalid" }
        #expect(fallback == Generator.adaptiveOfflineQuestions(for: .xianxia, roleKind: .canon, roleName: "林"))
        let six = (1...6).map { Generator.Question(question: "问题\($0)", placeholder: "描述", suggestions: ["甲", "乙"], dimension: "维度\($0)") }
        let json = String(decoding: try JSONEncoder().encode(six), as: UTF8.self)
        let parsed = try await Generator.generateQuestions(draft) { _, _ in json }
        #expect(parsed == six)
    }

    @Test func legacyProfileDecodesAndAnchorsPlayerIdentity() throws {
        let data = Data(#"{"identity":"信使","personality":"谨慎","background":"山城","entryHook":"送信"}"#.utf8)
        var profile = try JSONDecoder().decode(StoryCharacterProfile.self, from: data)
        #expect(profile == StoryCharacterProfile(identity: "信使", personality: "谨慎", background: "山城", entryHook: "送信"))
        var session = StorySession(id: UUID(), bookID: "book", versionID: "version", bookTitle: "开篇", roleKind: .canon, roleName: "林", premise: "值夜", opening: "入夜。", presetID: nil, createdAt: Date())
        func identity(_ session: StorySession) -> String? {
            StorySceneBrief(session: session, turns: [], memory: .empty, action: "进门").entries.first { $0.layer == .playerIdentity }?.text
        }
        let original = "我扮演原著角色：林。身份说明：值夜"
        #expect(identity(session) == original)
        profile.worldGenre = "都市现代"; profile.traits = ["B": "慢语", "A": "成年"]
        profile.qaRecords = [.init(dimension: "性格", question: "如何回答？", answer: "先听"), .init(dimension: "待定", question: "略过", answer: " \n")]
        session.profile = profile
        let anchor = profile.formattedAnchorText
        #expect(identity(session) == original + "\n" + anchor)
        #expect(anchor.contains("都市现代") && anchor.contains("信使") && anchor.contains("A：成年\nB：慢语"))
        #expect(anchor.contains("如何回答？") && anchor.contains("先听") && !anchor.contains("略过"))
    }

    @Test func openingUpdateRestoresFullDossierAfterReopen() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "林", premise: "")
        let profile = StoryCharacterProfile(worldGenre: "都市现代", traits: ["职业": "编辑"], qaRecords: [
            .init(dimension: "底线", question: "坚持什么？", answer: "守信"), .init(dimension: "底线", question: "还有呢？", answer: "不失约")])
        let updated = try await f.service.updateStoryOpening(sessionID: s.id, customOpening: "进门", profile: profile)
        #expect(updated.profile == profile && updated.customOpening == "进门")
        _ = try await f.service.updateStoryOpening(sessionID: s.id, customOpening: "敲门")
        let reopened = try LibraryStore(root: f.managed)
        let saved = try #require(try await reopened.storySessions().first { $0.id == s.id })
        #expect(saved.profile == profile && saved.customOpening == "敲门" && saved.opening == s.opening)
    }

    @Test func typographyPersistsClampedValuesAndResetsToPreset() throws {
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = StoryTypographyStore.load(defaults: defaults)
        #expect(initial.isDefault && initial.followPresetHTMLFont && initial.fontFamily == .followStyle)
        let id = String(repeating: "ab", count: 32)
        let settings = StoryReadingTypography(fontFamily: .customImported, customFontID: id, fontSize: 80, lineSpacing: -1, paragraphSpacing: 40, followPresetHTMLFont: false)
        StoryTypographyStore.save(settings, defaults: defaults)
        let saved = StoryTypographyStore.load(defaults: defaults)
        #expect(saved.fontSize == 30 && saved.lineSpacing == 2 && saved.paragraphSpacing == 28)
        #expect(saved.customFontID == id && saved.fontFamily == .customImported && !saved.followPresetHTMLFont)
        let lower = StoryReadingTypography(fontSize: 0, lineSpacing: 99, paragraphSpacing: 0).validated
        #expect(lower.fontSize == 13 && lower.lineSpacing == 20 && lower.paragraphSpacing == 6)
        #expect(StoryReadingTypography(fontFamily: .customImported, customFontID: "not-a-font").isDefault)
        StoryTypographyStore.reset(defaults: defaults)
        #expect(defaults.object(forKey: StoryTypographyStore.storageKey) == nil)
        #expect(StoryTypographyStore.load(defaults: defaults) == .default)
    }
}
