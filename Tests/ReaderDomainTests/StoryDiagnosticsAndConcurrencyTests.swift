import Foundation
import Testing
@testable import ReaderDomain

private actor WorkMeter {
    var active = 0, peak = 0
    var open = false
    var events: [Bool] = []
    func record(_ state: Bool) { events.append(state) }
    func release() { open = true }
    func work() async throws {
        active += 1; peak = max(peak, active)
        defer { active -= 1 }
        let deadline = ContinuousClock.now + .seconds(10)
        while !open {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

private func eventually(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(await condition()) {
        guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(2))
    }
}

struct StoryDiagnosticsAndConcurrencyTests {
    private let root = "https://fixture.invalid/v1"
    private typealias Checker = StoryModelHealthChecker

    @Test func catalogReportsExactNearMissingAndEmptyNames() async throws {
        for kind: StoryEndpointHealthReport.Kind in [.chat, .image] {
            func check(_ model: String) async throws -> StoryEndpointHealthReport {
                try await Checker.check(kind, endpoint: root, model: model, approvedLANEndpoint: nil) { target in
                    #expect(target == root + (kind == .image ? "/images/generations" : "/chat/completions"))
                    return ["gpt-image-2.6"]
                }
            }
            let exact = try await check("gpt-image-2.6"), near = try await check("GPT-2.6_image")
            #expect(exact.status == .ok && exact.kind == kind && exact.matchedModelInCatalog == true)
            #expect(exact.latencyMs != nil && near.status == .warning && near.matchedModelInCatalog == false)
            #expect(near.suggestedModelName == "gpt-image-2.6" && near.suggestedAction == .useModelSuggestion("gpt-image-2.6"))
            let typo = try await check("gpt-2.6-image")
            #expect(typo.suggestedAction == near.suggestedAction)
            let missing = try await check("elsewhere"), empty = try await check("")
            #expect(missing.status == .warning && missing.suggestedAction == .none)
            #expect(empty.status == .ok && empty.matchedModelInCatalog == nil && empty.detail.contains("1"))
        }
    }

    private func checkSavedTextCredentials() throws {
        typealias Vault = StoryModelVault
        let runtime = StoryModelRuntimeSettings(streamEnabled: false)
        let chat = Vault.Record(endpoint: root + "/chat/completions", model: "chat", apiKey: "chat-key",
                                approvedLANEndpoint: nil, runtime: runtime)
        let moved = "https://other.invalid/custom/chat/completions"
        var written: Vault.Record?
        try Vault.savePreservingKey(endpoint: moved, model: "updated", readRecord: { chat }, writeRecord: { written = $0 })
        #expect(written?.apiKey == chat.apiKey && written?.endpoint == moved && written?.model == "updated")
        #expect(written?.runtime == runtime)
        do {
            try Vault.savePreservingKey(endpoint: moved, model: "updated", readRecord: { nil },
                                        writeRecord: { _ in Issue.record("Wrote without an existing record") })
            Issue.record("Expected a missing configuration error")
        } catch StoryModelVaultError.configurationChanged { }

        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        func summaryKey(_ endpoint: String, reuse: Bool = false) throws -> String? {
            try Vault.summaryKey(sameOriginAs: endpoint, reuseChatKey: reuse, storage: storage, readChat: { chat })
        }
        let first = try Vault.saveSummaryConfiguration(endpoint: root, model: chat.model, apiKey: "summary-key",
                                                       keepExistingKey: true, reuseChatKey: true, runtime: runtime,
                                                       storage: storage, readChat: { throw StoryModelVaultError.unavailable })
        #expect(first.runtime == runtime)
        #expect(try summaryKey(root) == "summary-key")
        let suite = UUID().uuidString, prefs = try #require(UserDefaults(suiteName: suite)); defer { prefs.removePersistentDomain(forName: suite) }
        #expect(!StoryFateDiceSettings.isEnabled(defaults: prefs) && StoryFateDiceSettings.showRollBadge(defaults: prefs))
        let id = UUID(), other = UUID()
        StoryFeatureModelRouting.setProfileID(id, for: .fateDiceJudge, defaults: prefs)
        #expect(StoryFeatureModelRouting.profileID(for: .fateDiceJudge, defaults: prefs) == id && StoryFeatureModelRouting.profileID(for: .stageSummary, defaults: prefs) == nil)
        var frozen = try chat.validated(); frozen.featureBinding = (.fateDiceJudge, id)
        let entries = [(id,"bound-key"), (other,"different-key")].map { pair -> [String: Any] in
            ["metadata":["id":pair.0.uuidString, "name":"Fixture", "role":"chat", "endpoint":chat.endpoint, "model":chat.model], "apiKey":pair.1]
        }
        let fixtureBytes = try JSONSerialization.data(withJSONObject: ["entries":entries])
        let profiles = Vault.ProfileStorage(read: { fixtureBytes }, write: { _ in })
        #expect(try Vault.readRecord(matching: frozen, storage: profiles, defaults: prefs, readChat: { chat })?.apiKey == "bound-key")
        let legacy = try #require(try Vault.readRecord(matching: frozen, storage: profiles, defaults: prefs, readChat: { chat }))
        #expect(legacy.directStorySend == nil)
        #expect(throws: StoryModelVaultError.self) { try Vault.credential(for: frozen, record: legacy, requireDirectApproval: true) }
        let defaultSummary = try #require(try Vault.readRecord(matching: first, storage: storage, readChat: { chat }))
        #expect(defaultSummary.directStorySend == false)
        #expect(throws: StoryModelVaultError.self) { try Vault.credential(for: first, record: defaultSummary, requireDirectApproval: true) }
        let approved = try Vault.saveSummaryConfiguration(endpoint: root, model: chat.model, apiKey: "summary-key", runtime: runtime, directStorySend: true, storage: storage, readChat: { chat })
        let approvedRecord = try #require(try Vault.readRecord(matching: approved, storage: storage, readChat: { chat }))
        #expect(try Vault.credential(for: approved, record: approvedRecord, requireDirectApproval: true) == "summary-key")
        StoryFeatureModelRouting.setProfileID(other, for: .fateDiceJudge, defaults: prefs)
        #expect(try Vault.readRecord(matching: frozen, storage: profiles, defaults: prefs, readChat: { chat }) == nil)
        let primary = try chat.validated()
        #expect(first == primary && first.credentialScope == .summary && primary.credentialScope == .chat)
        #expect(try transportKey(first) == "summary-key")
        #expect(try transportKey(primary) == chat.apiKey)
        try Vault.saveSummaryConfiguration(endpoint: moved, model: "summary", apiKey: "", keepExistingKey: true,
                                          reuseChatKey: true, storage: storage, readChat: { throw StoryModelVaultError.unavailable })
        #expect(try summaryKey(moved) == "summary-key")
        #expect(try summaryKey(root) == nil)
        #expect(try summaryKey(root, reuse: true) == chat.apiKey)

        func onboarding(_ endpoint: String, _ key: String = "", keep: Bool = false, summary: Bool = false,
                        primary: Bool = false) throws -> StoryModelConfiguration {
            try Vault.saveOnboardingConfiguration(endpoint: endpoint, model: chat.model, apiKey: key, keepExistingKey: keep,
                                                 reuseChatKey: primary, reuseSummaryKey: summary, runtime: runtime,
                                                 storage: storage, readChat: { chat })
        }
        func transportKey(_ config: StoryModelConfiguration) throws -> String? {
            guard let record = try Vault.readRecord(matching: config, storage: storage, readChat: { chat }) else { return nil }
            return try Vault.credential(for: config, record: record)
        }
        #expect(try Vault.loadOnboardingConfiguration(storage: storage) == nil)
        // Even at the identical chat endpoint/model, each configuration selects its own credential.
        let dedicated = try onboarding(root, "onboarding-key", keep: true, summary: true, primary: true)
        let loaded = try #require(try Vault.loadOnboardingConfiguration(storage: storage))
        #expect(loaded == dedicated && loaded.runtime == runtime)
        #expect(try transportKey(loaded) == "onboarding-key")
        #expect(try transportKey(chat.validated()) == chat.apiKey)
        let preserved = try onboarding(moved, keep: true, summary: true, primary: true)
        #expect(try transportKey(preserved) == "onboarding-key")
        #expect(try Vault.onboardingKey(sameOriginAs: root, reuseSummaryKey: false, reuseChatKey: false,
                                       storage: storage, readChat: { chat }) == nil)
        let reusedSummary = try onboarding(root, summary: true, primary: true)
        #expect(try transportKey(reusedSummary) == "summary-key")
        try Vault.clearOnboardingConfiguration(storage: storage)
        #expect(try Vault.loadOnboardingConfiguration(storage: storage) == nil)
        // With the preferred slot gone, only an exact endpoint/model match can supply a fallback.
        #expect(try transportKey(reusedSummary) == chat.apiKey)
        #expect(try transportKey(preserved) == nil)
        #expect(try summaryKey(moved) == "summary-key")

        try Vault.clearSummaryConfiguration(storage: storage)
        do {
            _ = try onboarding(root, keep: true, summary: true)
            Issue.record("Missing onboarding and summary credentials should reject the save")
        } catch StoryModelVaultError.invalidKey { }
        let reusedChat = try onboarding(moved, keep: true, summary: true, primary: true)
        #expect(try transportKey(reusedChat) == chat.apiKey)
        #expect(try summaryKey(moved) == nil)
        #expect(try summaryKey(moved, reuse: true) == chat.apiKey)
        do {
            try Vault.saveSummaryConfiguration(endpoint: moved, model: "summary", apiKey: "", keepExistingKey: true,
                                              storage: storage, readChat: { chat })
            Issue.record("Silently reused chat without permission")
        } catch StoryModelVaultError.invalidKey { }
        try Vault.saveSummaryConfiguration(endpoint: moved, model: "summary", apiKey: "", keepExistingKey: true,
                                          reuseChatKey: true, storage: storage, readChat: { chat })
        #expect(try summaryKey(moved) == chat.apiKey)
        let local = "http://localhost/v1/chat/completions"
        let anonymous = try Vault.saveSummaryConfiguration(endpoint: local, model: "local", apiKey: "", approvedLANEndpoint: local,
                                                           storage: storage, readChat: { throw StoryModelVaultError.unavailable })
        #expect(anonymous.endpoint.absoluteString == local)
        #expect(try summaryKey(local) == nil)
    }

    @Test func healthChecksGateHTTPAndSanitizeFailures() async throws {
        try checkSavedTextCredentials()
        let summary = try await Checker.checkSummary(endpoint: "http://localhost", model: "", apiKey: "",
                                                     approvedLANEndpoint: nil, reuseChatKey: true)
        let chat = try await Checker.checkChat(endpoint: "http://localhost", model: "", apiKey: "", approvedLANEndpoint: nil)
        let image = try await Checker.checkImage(endpoint: "http://localhost", model: "", apiKey: "",
                                                 approvedLANEndpoint: "http://localhost/v1/chat/completions", runMinimalGenerationProbe: true)
        let onboarding = try await Checker.checkOnboarding(endpoint: "http://localhost", model: "", apiKey: "",
                                                           approvedLANEndpoint: nil, reuseSummaryKey: true, reuseChatKey: true)
        for report in [chat, summary, onboarding, image] {
            #expect(report.status == .warning && report.suggestedAction == .approveHTTP && report.latencyMs == nil)
        }
        for code in [401, 403, 404, 503] {
            let result = try await Checker.check(.chat, endpoint: root, model: "x", approvedLANEndpoint: nil) { _ in
                throw StoryModelCatalog.Failure.status(code)
            }
            #expect(result.status == (code == 404 ? .warning : .failed))
            if code == 404 { #expect(result.detail.contains("手动")) }
            else if code != 503 { #expect(result.detail.contains("权限")) }
        }
        for code: URLError.Code in [.secureConnectionFailed, .cannotFindHost, .timedOut] {
            let failure = NSError(domain: NSURLErrorDomain, code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: "private-provider-text"])
            let report = try await Checker.check(.chat, endpoint: root, model: "", approvedLANEndpoint: nil) { _ in throw failure }
            #expect(report.status == .failed && report.detail == StoryModelConnectionError(failure).errorDescription)
            #expect(!report.detail.contains("private-provider-text") && !report.detail.contains(root))
        }
    }

    @Test func imageCatalogRepairsAuthorizationAndProtocol() async throws {
        let cache = StoryModelVault.ConfigCache()
        var reads = 0
        var record: StoryModelVault.Record? = nil
        func lookup() throws -> StoryModelVault.Metadata {
            try cache.value(\.chat, .chat) { reads += 1; return record }
        }
        #expect(try !lookup().hasKey)
        record = .init(endpoint: root + "/chat/completions", model: "fixture", apiKey: "sample", approvedLANEndpoint: nil)
        #expect(try !lookup().hasKey && reads == 1) // Cached absence; no extra IPC.
        cache.chat = nil // A successful vault write invalidates this slot.
        let updated = try lookup()
        #expect(updated.hasKey(for: root) && !updated.hasKey(for: "https://other.invalid") && reads == 2)
        for canReuse in [true, false] {
            let report = try await Checker.check(.image, endpoint: root, model: "x", approvedLANEndpoint: nil,
                                                  canReuseChatKey: { target in
                StoryModelVault.hasSavedKey(sameOriginAs: target) {
                    .init(endpoint: (canReuse ? root : "https://other.invalid/v1") + "/chat/completions",
                          model: "fixture", apiKey: "fixture", approvedLANEndpoint: nil)
                }
            }) { _ in
                throw StoryModelCatalog.Failure.status(401)
            }
            #expect(report.status == .failed && report.suggestedAction == (canReuse ? .reuseChatKey : .none))
        }
        for name in ["gemini-2-flash-image", "nano-banana-pro", "gpt-image-1", "grok-imagine-x", "dall-e-3"] {
            let wantsChat = name.hasPrefix("gemini") || name.hasPrefix("nano")
            let endpoint = wantsChat ? root : root + "/chat/completions"
            let report = try await Checker.check(.image, endpoint: endpoint, model: name, approvedLANEndpoint: nil) { _ in [name] }
            #expect(report.status == .warning && report.matchedModelInCatalog == true)
            #expect(report.suggestedAction == (wantsChat ? .switchImageToChatEndpoint : .switchImageToStandardEndpoint))
        }
    }

    @Test func billableProbeClassifiesOnlyExplicitEndpointRejections() async throws {
        for route in ["images/generations", "chat/completions"] {
            let endpoint = root + "/" + route
            let report = try await Checker.check(.image, endpoint: endpoint, model: "fixture", approvedLANEndpoint: nil, probeFetch: { config in
                let body = Data("{\"error\":{\"message\":\"model not supported on /v1/\(route) private-provider-text\"}}".utf8)
                if let mismatch = StoryImageGenerator.probeMismatch(status: 400, endpoint: config.endpoint, body: body) { throw mismatch }
                throw StoryModelTransportError.http(400)
            }) { _ in Issue.record("Probe unexpectedly fetched a catalog"); return [] }
            #expect(report.status == .warning && !report.detail.contains("private-provider-text"))
            #expect(report.suggestedAction == (route == "images/generations" ? .switchImageToChatEndpoint : .switchImageToStandardEndpoint))
            #expect(StoryImageGenerator.probeMismatch(status: 400, endpoint: URL(string: endpoint)!, body: Data("invalid size".utf8)) == nil)
        }
    }

    @Test func limiterBoundsPeakAcrossFourOperations() async throws {
        let limiter = StoryImageGenerationLimiter(maxConcurrent: 2), meter = WorkMeter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { try await limiter.run { try await meter.work() } } }
            try await eventually { await meter.active == 2 }
            try await eventually { await limiter.waitingCount() == 2 }
            await meter.release()
            try await group.waitForAll()
        }
        #expect(await meter.peak == 2)
        #expect(await limiter.activeCount() == 0)
        #expect(await limiter.waitingCount() == 0)
    }

    @Test func queuedCancellationDoesNotConsumeNextPermit() async throws {
        let limiter = StoryImageGenerationLimiter(maxConcurrent: 1), meter = WorkMeter()
        let first = Task { try await limiter.run { try await meter.work() } }
        defer { first.cancel() }
        try await eventually { await meter.active == 1 }
        let cancelled = Task { try await limiter.run { Issue.record("Executed cancelled operation") } }
        try await eventually { await limiter.waitingCount() == 1 }
        let next = Task { try await limiter.run(onQueueStateChange: { await meter.record($0) }) { 42 } }
        defer { next.cancel() }
        try await eventually { await limiter.waitingCount() == 2 }
        cancelled.cancel()
        do { try await cancelled.value; Issue.record("Expected cancellation") } catch is CancellationError { }
        #expect(await limiter.waitingCount() == 1)
        await limiter.setLimit(2)
        #expect(try await next.value == 42)
        #expect(await meter.events == [true, false])
        await meter.release(); try await first.value
        #expect(await limiter.activeCount() == 0)
    }

    @Test func imageRuntimeSettingsPersistClampedPreferences() async throws {
        let suite = UUID().uuidString, settings = StoryImageRuntimeSettings.self
        let defaults = try #require(UserDefaults(suiteName: suite))
        let original = await StoryImageGenerationLimiter.shared.currentLimit()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(settings.autoGenerateEnabled(defaults: defaults) && settings.maxConcurrent(defaults: defaults) == 2)
        settings.setAutoGenerateEnabled(false, defaults: defaults)
        #expect(!settings.autoGenerateEnabled(defaults: defaults))
        settings.setMaxConcurrent(-3, defaults: defaults)
        #expect(settings.maxConcurrent(defaults: defaults) == 1)
        settings.setMaxConcurrent(12, defaults: defaults)
        #expect(settings.maxConcurrent(defaults: defaults) == 4)
        try await eventually { await StoryImageGenerationLimiter.shared.currentLimit() == 4 }
        await StoryImageGenerationLimiter.shared.setLimit(original)
    }

    @Test func fingerprintTracksOnlyEnabledOrderedRuleSemantics() throws {
        func fingerprint(_ rule: StoryRegexRule) -> String { StoryRegexPipeline().addingPresetRules([rule]).cacheFingerprint }
        func rule(_ pattern: String = "/a/g", _ replacement: String = "b", _ stage: StoryRegexRule.Stage = .display,
                  _ placement: [Int] = [], enabled: Bool = true) -> StoryRegexRule {
            .init(name: "fixture", pattern: pattern, replacement: replacement, enabled: enabled, stages: [stage], placement: placement)
        }
        let expected = fingerprint(rule())
        #expect(expected == fingerprint(rule()))
        for changed in [rule("a2"), rule("/a/i"), rule("/a/g", "c"), rule("/a/g", "b", .promptHistory),
                        rule("/a/g", "b", .display, [2]), rule(enabled: false)] {
            #expect(fingerprint(changed) != expected)
        }
        #expect(fingerprint(rule(enabled: false)) == StoryRegexPipeline().cacheFingerprint)
        let a = try StoryRegexPipeline.Rule(.display, pattern: "a", replacement: "b")
        let b = try StoryRegexPipeline.Rule(.display, pattern: "b", replacement: "c")
        #expect(StoryRegexPipeline([a, b]).cacheFingerprint != StoryRegexPipeline([b, a]).cacheFingerprint)
    }

    @Test func presetDiagnosticsExerciseRealNyDisplayPipeline() {
        let cot = StoryRegexRule(name: "Ny预设一步正则", pattern: "(?s)<thinking>.*?</thinking>", replacement: "", enabled: true, stages: [.display], placement: [2])
        let remove = StoryRegexRule(name: "Ny-去除之前的四个选项", pattern: "(?s)<small>.*?</small>", replacement: "", enabled: true, stages: [.display], placement: [2])
        let card = StoryRegexRule(name: "Ny-4个选项沉浸式互动", pattern: remove.pattern, replacement: "<div onclick='choose()'>选择</div>", enabled: true, stages: [.display], placement: [2])
        let broken = StoryRegexRule(name: "无效", pattern: "(", replacement: "", enabled: true, stages: [.promptHistory], placement: [])
        func version(_ rules: [StoryRegexRule]) -> StoryPresetVersion {
            .init(summary: .init(id: "ny", name: "Ny", canSelect: true), entries: [
                .init(identifier: "style", role: "system", enabled: true, content: "用 `心声`、<thinking> 和 <small>。", isHistory: false)
            ], issues: [], parameters: [:], ignoredFields: [], regexRules: rules).authorizingPresetRegex(true)
        }
        let report = StoryPresetDiagnostics.diagnose(version([cot, remove, card, broken]), blockRenderEnabled: false)
        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.category.rawValue, $0) })
        #expect(items.count == 5 && items["innerThought"]?.severity == .ok)
        #expect(items["thinkingCoT"]?.matchedRuleNames == [cot.name] && items["thinkingCoT"]?.severity == .ok)
        #expect(items["actionChoices"]?.severity == .attention && items["actionChoices"]?.matchedRuleNames == [remove.name, card.name])
        #expect(items["frontendHTML"]?.severity == .attention && items["regexPipeline"]?.matchedRuleNames == [broken.name])
        let preview = report.samplePreview
        #expect(preview.extractedThinking != nil && !preview.displayProse.contains("<thinking>") && preview.hasInnerThoughtSpans)
        #expect(preview.extractedChoices.isEmpty && preview.extractedTips == nil && !preview.hasFrontendHTMLBlock)
        let interactive = StoryPresetDiagnostics.diagnose(version([card]), interactiveBridgeEnabled: false)
        #expect(interactive.items.first(where: { $0.category == .frontendHTML })?.severity == .attention)
        #expect(interactive.samplePreview.hasFrontendHTMLBlock)
        let native = StoryPresetDiagnostics.diagnose(version([])).samplePreview
        #expect(native.extractedChoices.first == "拆开信封" && native.extractedTips == "雨声渐近。")
    }

    @Test func inlineSingleRequestFateDiceProvidesDeterministicPromptAndBadge() {
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        #expect(StoryFateDiceSettings.executionMode(defaults: prefs) == .inlineSingleRequest)
        var attrs = StoryCharacterAttributes()
        attrs[.martial] = 8
        attrs[.wit] = 6
        let profile = StoryCharacterProfile(
            attributes: attrs,
            difficulty: .hard,
            realm: .init(id: "ning-shen", name: "凝神境", cost: 0, summary: "初窥门径", promptRule: "不可越阶硬撼高境")
        )
        let hybrid = StoryFateDiceJudge.inlineRuling(profile: profile, mode: .hybrid, luck: -12)
        #expect(hybrid.isInlineMerged && hybrid.roll == -12)
        #expect(hybrid.ruling.contains("单次内联战局裁决") && hybrid.ruling.contains("凝神境") && hybrid.ruling.contains("-12"))
        #expect(hybrid.badgeText.contains("单次合并") && hybrid.badgeText.contains("-12"))
        let pure = StoryFateDiceJudge.inlineRuling(profile: profile, mode: .aiRealismOnly, luck: 10)
        #expect(pure.isInlineMerged && pure.roll == 0 && pure.ruling.contains("关闭随机骰点"))
        #expect(pure.badgeText == "⚖️ 单次写实判定（无随机骰）")
    }
}
