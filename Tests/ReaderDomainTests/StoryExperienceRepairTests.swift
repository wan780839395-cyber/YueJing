import Foundation
import Testing
@testable import ReaderDomain

struct StoryExperienceRepairTests {
    @Test func longHistoryUsesSnapshotInsteadOfFixedWindow() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "甲", premise: "")
        let store = f.service.store
        _ = try await store.storyMemoryContext(sessionID: s.id, action: "走", recentStart: 1, expectedTurns: 0)
        for i in 0..<10 { _ = try await store.playStoryTurn(sessionID: s.id, expectedCount: i, action: "前行\(i)") }
        var config = try StoryModelVault.configuration(endpoint: "https://fixture.invalid", model: "fixture")
        for limit: Int? in [nil, 4] {
            config.runtime.contextTurnLimit = limit
            let start = limit == nil ? 1 : 7
            _ = try await store.storyMemoryContext(sessionID: s.id, action: "停", recentStart: start, expectedTurns: 10)
            let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: 10, action: "停", configuration: config)
            #expect(draft.omittedTurns == start - 1)
        }
        // Interleave a second writer between the generation's turn snapshot and the memory read.
        let snapshot = try await store.storyTurns(sessionID: s.id).count
        let other = try LibraryStore(root: f.managed)
        _ = try await other.playStoryTurn(sessionID: s.id, expectedCount: snapshot, action: "抢先过桥")
        do {
            _ = try await store.storyMemoryContext(sessionID: s.id, action: "停", recentStart: 1, expectedTurns: snapshot)
            Issue.record("Accepted stale turn snapshot")
        } catch StoryTurnError.staleCount { }
    }

    @Test func imageKeyRetentionAndCatalogRespectOrigin() throws {
        let root = "https://proxy.invalid:8443/v1"
        let images = root + "/images/generations", chat = root + "/chat/completions"
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: images)!, model: "fixture")
        let image = StoryImageModelVault.Record(configuration: cfg, apiKey: "image", approvedLANEndpoint: nil)
        #expect(StoryImageModelVault.sameOrigin(images, chat))
        #expect(try StoryImageModelVault.retainedKey(for: chat, record: image) == "image")
        for other in ["http://proxy.invalid:8443", "https://proxy.invalid", "https://elsewhere.invalid:8443"] {
            #expect(!StoryImageModelVault.sameOrigin(images, other))
            do {
                _ = try StoryImageModelVault.retainedKey(for: other, record: image)
                Issue.record("Moved key between origins")
            } catch StoryModelVaultError.configurationChanged { }
        }
        func catalog(_ entered: String, _ imageKey: String?, _ savedChat: String) throws -> URLRequest {
            try StoryModelCatalog.request(endpoint: images, apiKey: entered, approvedLANEndpoint: nil, preferImageVaultKey: true,
                imageKey: { _ in imageKey }, read: { .init(endpoint: savedChat, model: "fixture", apiKey: "chat", approvedLANEndpoint: nil) })
        }
        #expect(try catalog("entered", "image", chat).value(forHTTPHeaderField: "Authorization") == "Bearer entered")
        #expect(try catalog("", "image", chat).value(forHTTPHeaderField: "Authorization") == "Bearer image")
        #expect(try catalog("", nil, chat).value(forHTTPHeaderField: "Authorization") == "Bearer chat")
        #expect(try catalog("", nil, "https://other.invalid/v1/chat/completions").value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func chatImageDecodesWrappedAndInlineRepresentations() async throws {
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let uri = "data:image/png;base64, A\nP\r\n8 B "
        let messages: [[String: Any]] = [
            ["images": [["image_url": uri]]], ["content": uri], ["content": "图：![media](\(uri))"],
            ["content": [["inline_data": ["data": "AP\n8B"]]]], ["content": [["image_url": ["url": uri]]]],
            ["content": [["text": "![media](\(uri))"]]]
        ]
        for message in messages {
            let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": message]]])
            let image = try await StoryImageGenerator.generate(prompt: "图", configuration: cfg) { request in
                #expect(request.httpMethod == "POST" && request.timeoutInterval == 120)
                return response
            }
            #expect(image == Data([0, 255, 1]))
        }
    }

    @Test func transportSeparatesHandshakeAndTrust() async throws {
        #expect(StoryModelConnectionError(URLError(.secureConnectionFailed)) == .tlsHandshake)
        for code: URLError.Code in [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                                    .serverCertificateNotYetValid, .clientCertificateRequired, .clientCertificateRejected] {
            #expect(StoryModelConnectionError(URLError(code)) == .tlsCertificate)
        }
        let wrapped = NSError(domain: NSURLErrorDomain, code: -1200, userInfo: [NSUnderlyingErrorKey: URLError(.serverCertificateUntrusted)])
        #expect(StoryModelConnectionError(wrapped) == .tlsCertificate)
        func attempts(_ failure: URLError.Code, unsent: Bool) async throws -> Int {
            var attempts = 0
            do {
                try await StoryModelSessionPolicy.retryOpeningHandshake(https: true, safeToReplay: { unsent }) {
                    attempts += 1
                    throw URLError(failure)
                } retry: {
                    attempts += 1
                    throw URLError(failure)
                } as Void
            } catch let error as URLError where error.code == failure { }
            return attempts
        }
        #expect(try await attempts(.secureConnectionFailed, unsent: true) == 2)
        #expect(try await attempts(.secureConnectionFailed, unsent: false) == 1)
        #expect(try await attempts(.serverCertificateUntrusted, unsent: true) == 1)
        #expect(try await attempts(.timedOut, unsent: true) == 1)
        let https = URL(string: "https://fixture.invalid")!
        #expect(!StoryModelSessionPolicy.request(to: https, key: "").assumesHTTP3Capable)
        #expect(StoryModelSessionPolicy.settings(for: https).tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(StoryModelRuntimeSettings.default.firstTokenTimeoutSeconds == 120)
        #expect(StoryModelRuntimeSettings.default.totalTimeoutSeconds == 300)
    }

    @Test func nativeReasoningPreservesStreamingAndJSON() throws {
        var parser = StoryModelSSEParser(format: .stream)
        let expected = "<thinking>\n甲乙\n</thinking>\n\n 正文 "
        var previews: [String] = []
        for delta in [#"{"reasoning_content":"甲"}"#, #"{"reasoning":"乙","content":""}"#, #"{"content":" 正文 "}"#] {
            for byte in "data: {\"choices\":[{\"delta\":\(delta)}]}\n\n".utf8 {
                if try parser.feed(byte) { previews.append(parser.text) }
            }
        }
        #expect(!parser.hasTerminalStop)
        #expect(throws: StoryModelTransportError.truncated) { try parser.finishReply() }
        for trailer in ["", "\n", "data: [DO", "data: [DONE]\n"] {
            var stopped = parser
            let stop = #"data: {"choices":[{"finish_reason":"stop"}]}"# + "\n\n"
            for byte in (stop + trailer).utf8 { _ = try stopped.feed(byte) }
            #expect(stopped.hasTerminalStop && !stopped.done)
            let reply = try stopped.finishReply()
            #expect(reply.text == expected && reply.calls.isEmpty)
        }
        for byte in "data: [DONE]\n\n".utf8 { _ = try parser.feed(byte) }
        let actual = try parser.finish()
        #expect(actual == expected && previews == ["<thinking>\n甲", "<thinking>\n甲乙", expected])
        func json(_ message: String) throws -> String {
            var p = StoryModelSSEParser(format: .json)
            for byte in "{\"choices\":[{\"message\":\(message),\"finish_reason\":\"stop\"}]}".utf8 { _ = try p.feed(byte) }
            return try p.finish()
        }
        #expect(try json(#"{"reasoning":"甲乙","content":" 正文 "}"#) == expected)
        #expect(try json(#"{"content":" 正文\r\n"}"#).utf8.elementsEqual(" 正文\r\n".utf8))
        #expect(throws: StoryModelTransportError.empty) { try json(#"{"reasoning_content":"甲乙"}"#) }
    }

    @Test func thinkingExtractionRespectsFencesAndStreaming() {
        let fence = "```html\n<think>literal</think>\n```"
        let closed = StoryThinkingExtractor.extract(from: "<THINKING> 一 </thinking>正文\(fence)<think>二</THINK><thought_process>三</thought_process>")
        #expect(closed.thinking == "一\n\n二\n\n三" && closed.prose == "正文" + fence && !closed.isStreamingThinking)
        let live = StoryThinkingExtractor.extract(from: "甲<thought_process> 还没完", allowUnclosed: true)
        #expect(live.thinking == "还没完" && live.prose == "甲" && live.isStreamingThinking)
        #expect(StoryThinkingExtractor.extract(from: "正文<think", allowUnclosed: true).prose == "正文")
        #expect(StoryThinkingExtractor.extract(from: "正文<think>").prose == "正文<think>")
    }

    @Test func inlineFormattingPreservesUnmatchedDelimiters() {
        let fence = "```html\n`literal` *literal*\n```"
        let text = "甲`想法`<thought>乙</thought><inner>丙</inner>*斜* **粗** ***两者***" + fence + "尾`*"
        #expect(StoryProseInlineParser.parse(text) == [.plain("甲"), .innerThought("想法"), .innerThought("乙"), .innerThought("丙"),
            .italic("斜"), .plain(" "), .bold("粗"), .plain(" "), .boldItalic("两者"), .plain(fence + "尾`*")])
        let unpaired = "未闭`\n" + fence + "\n后`独白"
        #expect(StoryProseInlineParser.parse(unpaired) == [.plain(unpaired)])
        for line in ["***", "---", " * * * "] { #expect(StoryProseInlineParser.isSceneBreak(line)) }
        #expect(!StoryProseInlineParser.isSceneBreak("*正文*"))
    }

    @Test func imageStylesRoundTripAndComposeWithoutDuplicates() throws {
        typealias Store = StoryImageStyleStore
        typealias Style = StoryImageStylePreset
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let originalStyles = ["default", "anime-cel", "painterly-fantasy", "guofeng-ink", "cinematic-live",
                              "watercolor-ln", "gothic-oil", "cyberpunk-neon", "retro-film"]
        let initialStyles = Store.allPresets(defaults: defaults)
        #expect(initialStyles.map(\.id) == originalStyles + ["nextgen-3d-cg", "guofeng-paint", "anime-drawn",
                                                            "korean-illustration", "oil-classic",
                                                            "guofeng-cinema", "shinkai-light", "style-reference"])
        #expect(initialStyles.allSatisfy { $0.isBuiltIn })
        #expect(Store.selectedStyleID(defaults: defaults) == "default")
        Store.selectStyle(id: "nextgen-3d-cg", defaults: defaults)
        #expect(Store.selectedPreset(defaults: defaults).id == "nextgen-3d-cg")
        Store.selectStyle(id: "default", defaults: defaults)
        var custom = Style(id: "ink", name: "墨", subtitle: "纸", promptTokens: " ink wash ")
        #expect(Style.composePrompt(base: "  trees ", style: custom) == "ink wash, trees")
        #expect(Style.composePrompt(base: " trees, INK WASH ", style: custom) == "trees, INK WASH")
        #expect(Style.composePrompt(base: " trees ", style: nil) == "trees")
        #expect(Style.composePrompt(base: " trees ", style: Store.selectedPreset(defaults: defaults)) == "trees")
        Store.saveCustomPreset(custom, defaults: defaults); Store.selectStyle(id: custom.id, defaults: defaults)
        custom.name = "新墨"; Store.saveCustomPreset(custom, defaults: defaults)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(Store.selectedPreset(defaults: reopened) == custom && Store.customPresets(defaults: reopened) == [custom])
        Store.selectStyle(id: "anime-cel", defaults: defaults)
        #expect(Store.selectedPreset(defaults: defaults).isBuiltIn)
        Store.selectStyle(id: custom.id, defaults: defaults); Store.deleteCustomPreset(id: custom.id, defaults: defaults)
        #expect(Store.selectedStyleID(defaults: reopened) == "default" && Store.customPresets(defaults: reopened).isEmpty)
    }
}
