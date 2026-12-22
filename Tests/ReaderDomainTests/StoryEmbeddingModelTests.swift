import Foundation
import Testing
@testable import ReaderDomain

/// Each fixture owns an isolated preferences domain and synthetic Keychain image.
struct StoryEmbeddingModelTests {
    private final class Fixture {
        let suite: String
        let defaults: UserDefaults
        var data: Data?
        var chat: StoryModelVault.Record
        var store: StoryEmbeddingModelVault.Store {
            let storage = StoryModelVault.ProfileStorage(read: { self.data }, write: { self.data = $0 })
            return .init(storage: storage, defaults: defaults, readChat: { self.chat })
        }
        init(_ kind: StoryModelProtocol = .chat) throws {
            let domain = "StoryEmbeddingModelTests.\(UUID().uuidString)"
            suite = domain
            let prefs = try #require(UserDefaults(suiteName: domain))
            defaults = prefs
            let runtime = StoryModelRuntimeSettings(protocolSettings: .init(kind: kind))
            let target = try StoryModelVault.configuration(endpoint: "https://chat.invalid:8443/a/v1",
                                                            model: "demo", runtime: runtime)
            chat = .init(endpoint: target.endpoint.absoluteString, model: target.model,
                         apiKey: "fixture-primary", approvedLANEndpoint: nil, directStorySend: true,
                         runtime: runtime, embeddingBindingID: UUID())
        }
        deinit { defaults.removePersistentDomain(forName: suite) }
        func grant(profile: StoryEmbeddingProfile? = nil) throws -> StoryEmbeddingApproval {
            defaults.set(true, forKey: StoryEmbeddingModelVault.enabledKey)
            let config = try chat.validated()
            try store.approve(StoryEmbeddingApproval(chat: config, model: "vector", profile: profile))
            let granted = try store.active(for: config)
            return try #require(granted)
        }
    }
    private let target = "https://vector.invalid/a/v1/embeddings"

    @Test func embeddingProfilesStayLocalUntilSeparatelyAuthorized() throws {
        let f = try Fixture()
        f.chat.embeddingBindingID = nil // Legacy active chat.
        let chat = try f.chat.validated()
        let profile = try f.store.save(replacing: nil, name: "文", endpoint: target, model: "embed", apiKey: "fixture-vector")
        #expect(try f.store.snapshot().profiles == [profile])
        #expect(try f.store.active(for: chat) == nil)
        let proposal = try StoryEmbeddingApproval(chat: chat, model: profile.model, profile: profile)
        #expect(throws: StoryEmbeddingConsentError.self) { try f.store.approve(proposal) }
        f.defaults.set(true, forKey: StoryEmbeddingModelVault.enabledKey)
        #expect(try f.store.active(for: chat) == nil)
        let approved = try f.grant(profile: profile)
        #expect(approved.id != proposal.id)
        let presentation = StoryVectorMemoryConfig(enabled: true, topK: 5, remote: .approved(approved)).retrievalSummary
        #expect(presentation.contains(target) && presentation.contains("Top-5"))
        let json = String(decoding: try JSONEncoder().encode(approved), as: UTF8.self)
        let preferences = String(describing: f.defaults.persistentDomain(forName: f.suite))
        #expect(!json.contains("fixture-") && !presentation.contains("fixture-"))
        #expect(!preferences.contains("fixture-") && !preferences.contains("vector.invalid"))
        #expect(StoryVectorMemoryConfig(enabled: true).retrievalSummary.contains("本机"))
    }

    @Test func approvedSameServiceEmbeddingsPreserveChatAndTextTenant() throws {
        for kind in [StoryModelProtocol.chat, .text] {
            let f = try Fixture(kind)
            let chat = try f.chat.validated()
            let choice = try f.grant()
            let provider = try RemoteStoryEmbedding(.approved(choice), chat: chat)
            let request = try provider.request(for: ["过桥", "月色"], record: nil, store: f.store)
            #expect(request.url?.absoluteString == "https://chat.invalid:8443/a/v1/embeddings")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-primary")
            #expect(request.httpMethod == "POST" && !request.httpShouldHandleCookies)
            let bytes = try #require(request.httpBody)
            let body = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(Set(body.keys) == ["input", "model"])
            #expect(body["input"] as? [String] == ["过桥", "月色"])
            #expect(body["model"] as? String == "vector")
        }
    }

    @Test func independentEmbeddingUsesOnlyItsOwnCredentialEvenWithGeminiChat() throws {
        let f = try Fixture(.gemini)
        let chat = try f.chat.validated()
        #expect(throws: StoryEmbeddingConsentError.self) { try StoryEmbeddingApproval(chat: chat, model: "vector") }
        for key in ["fixture-vector", ""] {
            let profile = try f.store.save(replacing: nil, name: "独立", endpoint: target, model: "v2", apiKey: key)
            let selected = try f.grant(profile: profile)
            let provider = try RemoteStoryEmbedding(.approved(selected), chat: chat)
            let request = try provider.request(for: ["合成"], record: nil, store: f.store)
            #expect(request.url?.absoluteString == target)
            #expect(request.value(forHTTPHeaderField: "Authorization") == (key.isEmpty ? nil : "Bearer fixture-vector"))
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == nil)
        }
    }

    @Test func embeddingAuthorizationRevocationStopsTheNextBatchAndCannotBeReplayed() throws {
        let f = try Fixture()
        let original = f.chat
        let chat = try original.validated()
        let frozen = try f.grant()
        let provider = try RemoteStoryEmbedding(.approved(frozen), chat: chat)
        func oldRequest() throws { _ = try provider.request(for: ["历史"], record: nil, store: f.store) }
        try oldRequest()
        f.chat.directStorySend = false
        #expect(throws: StoryEmbeddingConsentError.self) { try oldRequest() }
        f.chat = original
        f.chat.embeddingBindingID = UUID()
        #expect(throws: StoryEmbeddingConsentError.self) { try oldRequest() }
        #expect(try f.store.snapshot().needsReview)
        f.chat = original
        var member = chat
        member.assignedProfileID = UUID()
        #expect(throws: StoryEmbeddingConsentError.self) { try RemoteStoryEmbedding(.approved(frozen), chat: member) }
        f.defaults.set(false, forKey: StoryEmbeddingModelVault.enabledKey)
        #expect(throws: StoryEmbeddingConsentError.self) { try oldRequest() }
        StoryEmbeddingModelVault.useLocal(defaults: f.defaults)
        f.defaults.set(true, forKey: StoryEmbeddingModelVault.enabledKey)
        #expect(try f.store.active(for: chat) == nil)
        try f.store.approve(frozen)
        #expect(throws: StoryEmbeddingConsentError.self) { try oldRequest() }
    }

    @Test func changingEmbeddingPathRequiresExplicitIndependentKeyAndFreshReview() throws {
        let f = try Fixture()
        let chat = try f.chat.validated()
        let profile = try f.store.save(replacing: nil, name: "旧", endpoint: target, model: "v", apiKey: "fixture-a")
        let original = try f.grant(profile: profile)
        let provider = try RemoteStoryEmbedding(.approved(original), chat: chat)
        let changed = target.replacingOccurrences(of: "/a/", with: "/b/")
        #expect(throws: StoryEmbeddingConsentError.self) {
            try f.store.save(replacing: profile, name: "新", endpoint: changed, model: "v", apiKey: nil)
        }
        #expect(try f.store.active(for: chat) == original)
        let replacement = try f.store.save(replacing: profile, name: "新", endpoint: changed, model: "v", apiKey: "fixture-b")
        #expect(try f.store.active(for: chat) == nil)
        #expect(throws: StoryEmbeddingConsentError.self) { try f.store.approve(original) }
        #expect(throws: StoryEmbeddingConsentError.self) { try f.store.delete(profile) }
        let renewed = try f.grant(profile: replacement)
        let current = try RemoteStoryEmbedding(.approved(renewed), chat: chat)
        #expect(provider.spaceID != current.spaceID)
        let request = try current.request(for: ["合成"], record: nil, store: f.store)
        #expect(request.url?.absoluteString == changed)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-b")
        try f.store.delete(replacement)
        #expect(throws: StoryEmbeddingConsentError.self) { try current.request(for: ["新"], record: nil, store: f.store) }
    }

    @Test func embeddingRejectsAmbiguousOrCleartextDestinationsBeforeStorage() throws {
        let f = try Fixture()
        for invalid in ["http://127.0.0.1/v1/embeddings", "vector.invalid/v1/embeddings",
                        "https://user@vector.invalid/a/embeddings", "https://vector.invalid/a/../embeddings",
                        "https://vector.invalid/%2e%2e/embeddings", "https://vector.invalid/a%2Fb/embeddings",
                        target + "?key=bad", target + "#secret", "https://vector.invalid/a/v1/chat/completions"] {
            #expect(throws: StoryEmbeddingConsentError.self) {
                try f.store.save(replacing: nil, name: "独立", endpoint: invalid, model: "embed", apiKey: "")
            }
        }
        #expect(f.data == nil)
        let local = try #require(URL(string: "http://127.0.0.1/v1/chat/completions"))
        let chat = StoryModelConfiguration(endpoint: local, model: "demo", directStorySend: true)
        #expect(throws: StoryEmbeddingConsentError.self) { try StoryEmbeddingApproval(chat: chat, model: "embed") }
    }

    private actor Capture: StoryRemoteEmbeddingProvider {
        nonisolated let spaceID = "synthetic-prose"
        private(set) var inputs: [String] = []
        func embeddings(for texts: [String]) async throws -> [[Double]] {
            inputs.append(contentsOf: texts)
            return texts.map { _ in [1, 0] }
        }
    }

    @Test func remoteHistoryOmitsHiddenMessagesControlsThinkingAndPromptExpansions() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let lines = #"""
        {"user_name":"访客","character_name":"守门人","chat_metadata":{}}
        {"name":"访客","is_user":true,"mes":"PRIVATE_ACTION"}
        {"name":"守门人","is_user":false,"mes":"<think>PRIVATE_THOUGHT</think>灯亮<json_patch>PRIVATE_PATCH</json_patch>\n<YJ_MEMORY_V1>\nPRIVATE_MEMORY"}
        {"name":"访客","is_user":true,"is_system":true,"mes":"PRIVATE_HIDDEN"}
        {"name":"系统","is_user":false,"is_system":true,"mes":"PRIVATE_SYSTEM"}
        {"name":"访客","is_user":true,"extra":{"type":"ooc"},"mes":"PRIVATE_OOC"}
        {"name":"访客","is_user":true,"mes":"PRIVATE_USER"}
        {"name":"旁白","is_user":false,"extra":{"type":"narrator"},"mes":"月升<details>PRIVATE_DETAILS</details><button>PRIVATE_LABEL</button><div>PRIVATE_PANEL"}
        {"name":"守门人","is_user":false,"mes":"<think>PRIVATE_UNCLOSED"}
        """#
        let branch = try await f.store.importStoryChat(StoryChatJSONL.inspect(Data(lines.utf8)), title: "门外")
        let history = try await f.store.storyTurns(sessionID: branch.id)
        #expect(history.map(\.messageKind) == [.pair, .user, .system, .ooc, .user, .narrator, .assistant])
        let replace = StoryRegexRule(name: "变更", pattern: "/灯亮/g", replacement: "PRIVATE_INJECTION",
                                     enabled: true, stages: [.promptHistory], placement: [2])
        let regex = StoryRegexPipeline().addingPresetRules([replace])
        let capture = Capture()
        for action in ["前进", "静候"] {
            let hits = try await StoryVectorMemory.references(sessionID: branch.id, turns: history,
                action: action, topK: 1, store: f.store, provider: capture, regex: regex)
            #expect(hits == ["第6幕：月升"])
            _ = try await StoryVectorMemory.references(sessionID: branch.id, turns: history, action: "仅预览", topK: 1,
                store: f.store, provider: LocalStoryEmbedding(preserveRemoteIndex: true), regex: regex)
        }
        #expect(await capture.inputs == ["前进", "灯亮", "月升", "静候"])
    }

    @Test func embeddingResponseOrderShapeAndCancellationAreCheckedOffline() async throws {
        let ordered = try RemoteStoryEmbedding.decode(Data(#"{"data":[{"index":1,"embedding":[2]},{"index":0,"embedding":[1]}]}"#.utf8), count: 2)
        #expect(ordered == [[1], [2]])
        for bad in [
            #"{"data":[{"index":0,"embedding":[1]},{"index":0,"embedding":[2]}]}"#,
            #"{"data":[{"index":0,"embedding":[1]},{"index":1,"embedding":[2,3]}]}"#,
            #"{"data":[{"index":1,"embedding":[]}]}"#
        ] {
            #expect(throws: StoryEmbeddingError.self) { try RemoteStoryEmbedding.decode(Data(bad.utf8), count: 2) }
        }
        let cancelled = Task {
            let f = try Fixture()
            let chat = try f.chat.validated()
            let choice = try f.grant()
            let provider = try RemoteStoryEmbedding(.approved(choice), chat: chat)
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try provider.request(for: ["合成"], record: nil, store: f.store); return false }
            catch is CancellationError { return true }
        }
        #expect(try await cancelled.value)
    }

    @Test func bigramLocalEmbeddingRanksExactChineseCompoundNamesAndGenerationDeduplicatesRecalledSummaries() async throws {
        let provider = LocalStoryEmbedding()
        let vecs = try await provider.embeddings(for: [
            "调查无字镇魂印的来历",
            "他在演武场摸出贴身的无字镇魂印稳住心神。",
            "无数文字留在印泥之上，小镇魂魄飘散。",
        ])
        let q = try #require(StoryVectorMemory.unit(vecs[0]))
        let exact = try #require(StoryVectorMemory.unit(vecs[1]))
        let scattered = try #require(StoryVectorMemory.unit(vecs[2]))
        let exactScore = zip(q, exact).reduce(0.0) { $0 + $1.0 * $1.1 }
        let scatteredScore = zip(q, scattered).reduce(0.0) { $0 + $1.0 * $1.1 }
        #expect(exactScore > scatteredScore)

        let session = StorySession(
            id: UUID(), bookID: "novel-mem", versionID: "v1", bookTitle: "问道录",
            roleKind: .original, roleName: "月", premise: "东洲学子", opening: "开篇。",
            presetID: nil, createdAt: Date()
        )
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1")), model: "test")
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        let draft = try StoryGenerationBuilder.prepare(
            session: session, turns: [], preset: nil, action: "查看印记",
            configuration: config, memory: .empty, tavern: tavern,
            vectorReferences: [
                "第1幕（正文）：月在演武场击败了陈少并护住了金发占星师。",
                "第2幕（正文）：月从师姐处得知无字镇魂印出自古剑宗遗迹。",
            ],
            tavernSummary: "前情：月在演武场击败了陈少并护住了金发占星师。"
        )
        let joined = draft.messages.map(\.content).joined(separator: "\n")
        #expect(joined.contains("无字镇魂印出自古剑宗遗迹"))
        // The already-summarized turn should not be duplicated into vector references.
        #expect(joined.components(separatedBy: "月在演武场击败了陈少并护住了金发占星师。").count == 2)
    }
}
