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

    @Test func healthChecksGateHTTPAndSanitizeFailures() async throws {
        let chat = try await Checker.checkChat(endpoint: "http://localhost", model: "", apiKey: "", approvedLANEndpoint: nil)
        let image = try await Checker.checkImage(endpoint: "http://localhost", model: "", apiKey: "",
                                                 approvedLANEndpoint: "http://localhost/v1/chat/completions", runMinimalGenerationProbe: true)
        for report in [chat, image] {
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
            ], issues: [], parameters: [:], ignoredFields: [], regexRules: rules)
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
}
