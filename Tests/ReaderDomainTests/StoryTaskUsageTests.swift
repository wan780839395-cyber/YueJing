import Foundation
import Testing
@testable import ReaderDomain

/// Drive the production transport with local bytes only. No vault, endpoints
/// or URLSession calls are needed to exercise the consumption boundary.
struct StoryTaskUsageTests {
    private static func reply(_ text: String, protocolKind: StoryModelProtocol = .chat,
                              stream: Bool = false, tools: Bool = false, stops: [String] = []) async throws -> StoryModelReply {
        let url = try #require(URL(string: "https://usage-fixture.invalid/never-sent"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": stream ? "text/event-stream" : "application/json"]))
        let (bytes, writer) = AsyncStream<UInt8>.makeStream()
        for byte in text.utf8 { writer.yield(byte) }
        writer.finish()
        return try await StoryModelTransport.receiveReply(bytes, response: response, allowsTools: tools,
                                                          protocolKind: protocolKind, stopSequences: stops) { _ in }
    }

    private static func frame(_ json: String) -> String { "data: \(json)\r\n\r\n" }

    private static func chat(_ usage: String) -> String {
        #"{"choices":[{"message":{"content":"合成正文"},"finish_reason":"stop"}],"usage":\#(usage)}"#
    }

    @Test func terminalSignalAndCumulativeStreamReceiptsCountOneResponse() async throws {
        let id = UUID()
        let stream = Self.frame(#"{"choices":[{"delta":{"content":"灯火"}}],"usage":{"prompt_tokens":10,"completion_tokens":1}}"#)
            + Self.frame(#"{"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"completion_tokens":2}}"#)
            + Self.frame(#"{"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":4,"total_tokens":14,"note":"不应记录"}}"#)
            + Self.frame(#"{"choices":[],"usage":{"total_tokens":14}}"#)
            + Self.frame(#"{"choices":[],"usage":{"prompt_tokens":10}}"#)
            + Self.frame("[DONE]")
            + Self.frame(#"{"choices":[],"usage":{"total_tokens":999}}"#)
        let body = try await StoryTaskUsage.registering(id) {
            try await Self.reply(stream, stream: true).text
        }
        let usage = try #require(StoryTaskUsage.take(id))
        #expect(body == "灯火")
        #expect(usage.inputTokens == 10 && usage.outputTokens == 4 && usage.totalTokens == 14)
        #expect(!usage.isPartial && StoryTaskUsage.take(id) == nil)
        let stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(usage))
        let object = try #require(stored as? [String: Any])
        #expect(Set(object.keys) == ["inputTokens", "outputTokens", "totalTokens", "isPartial"])
    }

    @Test func scheduledToolAndGeminiRoundsSumOnlyReceivedCounts() async throws {
        let session = UUID()
        let scheduler = StoryTaskScheduler(policy: .init())
        let tool = #"{"choices":[{"message":{"tool_calls":[{"id":"call1","type":"function","function":{"name":"test","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":11,"completion_tokens":4,"total_tokens":15}}"#
        let gemini = Self.frame(#"{"candidates":[{"content":{"parts":[{"text":"落月"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":6,"candidatesTokenCount":1}}"#)
            + Self.frame(#"{"usageMetadata":{"promptTokenCount":6,"candidatesTokenCount":2,"thoughtsTokenCount":8,"totalTokenCount":16}}"#)
            + Self.frame("[DONE]")
        let result = try await scheduler.run(.story, sessionID: session, turn: 1, automatic: false) {
            let first = try await Self.reply(tool, tools: true)
            guard first.calls.first?.id == "call1" else { throw StoryModelTransportError.unsupportedTools }
            return try await Self.reply(gemini, protocolKind: .gemini, stream: true).text
        }
        #expect(result == "落月")
        let snapshot = await scheduler.snapshot(sessionID: session, turn: 1)
        let entry = try #require(snapshot.entries.first)
        let usage = try #require(entry.usage)
        #expect(entry.phase == .succeeded && entry.attempts == 1 && snapshot.entries.count == 1)
        #expect(usage.inputTokens == 17 && usage.outputTokens == 6 && usage.totalTokens == 31)
        #expect(!usage.isPartial && StoryTaskUsage.take(entry.id) == nil)
    }

    @Test func absentMalformedAndUnknownCountersDoNotChangeSuccessfulResponses() async throws {
        let id = UUID()
        try await StoryTaskUsage.registering(id) {
            for malformed in ["null", "false", "[]", #""ignored""#,
                              #"{"prompt_tokens":-2,"completion_tokens":true,"total_tokens":1.5}"#,
                              #"{"prompt_tokens":999999999999999999999,"total_tokens":"8","text":"ignored"}"#] {
                let result = try await Self.reply(Self.chat(malformed))
                #expect(result.text == "合成正文")
            }
            let text = Self.frame(#"{"choices":[{"text":"清风","finish_reason":"stop"}]}"#)
                + Self.frame(#"{"choices":[],"usage":"unknown"}"#)
            let reply = try await Self.reply(text, protocolKind: .text, stream: true)
            #expect(reply.text == "清风")
            let localStop = Self.frame(#"{"choices":[{"text":"落雪<END>"}]}"#)
                + Self.frame(#"{"choices":[],"usage":{"total_tokens":999}}"#)
            let stopped = try await Self.reply(localStop, protocolKind: .text, stream: true, stops: ["<END>"])
            #expect(stopped.text == "落雪")
        }
        #expect(StoryTaskUsage.take(id) == nil)
    }

    @Test func textAndGeminiJSONPreservePartialCoverageWithoutInferringTotals() async throws {
        let id = UUID()
        let text = #"{"choices":[{"text":"第一轮","finish_reason":"stop"}],"usage":{"input_tokens":0,"output_tokens":8}}"#
        let gemini = #"{"candidates":[{"content":{"parts":[{"text":"第二轮"}]},"finishReason":"STOP"}],"usageMetadata":{"candidatesTokenCount":3}}"#
        _ = try await StoryTaskUsage.registering(id) { try await Self.reply(text, protocolKind: .text) }
        _ = try await StoryTaskUsage.registering(id) { try await Self.reply(gemini, protocolKind: .gemini) }
        let usage = try #require(StoryTaskUsage.take(id))
        #expect(usage.inputTokens == 0 && usage.outputTokens == 11)
        #expect(usage.totalTokens == nil && usage.isPartial)
    }

    @Test func failureAndCancellationReportReceiptsWithoutReplacingTheOriginalError() async throws {
        let failed = UUID(), cancelled = UUID()
        let incomplete = #"{"choices":[{"message":{"content":"截断"},"finish_reason":"length"}],"usage":{"total_tokens":44}}"#
        await #expect(throws: StoryModelTransportError.length) {
            try await StoryTaskUsage.registering(failed) { try await Self.reply(incomplete) }
        }
        let usage = try #require(StoryTaskUsage.take(failed))
        #expect(usage.totalTokens == 44 && usage.outputTokens == nil && usage.inputTokens == nil)
        await #expect(throws: CancellationError.self) {
            try await StoryTaskUsage.registering(cancelled) { () async throws -> Void in
                _ = try await Self.reply(Self.chat(#"{"completion_tokens":3}"#))
                throw CancellationError()
            }
        }
        #expect(StoryTaskUsage.take(cancelled)?.outputTokens == 3)
    }

    @Test func nestedAndLateChildrenCannotPolluteAnotherTaskOrRetry() async throws {
        let parent = UUID(), child = UUID()
        let (gate, resume) = AsyncStream<Void>.makeStream()
        let delayed = try await StoryTaskUsage.registering(parent) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { _ = try await Self.reply(Self.chat(#"{"total_tokens":3}"#)) }
                group.addTask {
                    _ = try await StoryTaskUsage.registering(child) {
                        try await Self.reply(Self.chat(#"{"total_tokens":17}"#))
                    }
                }
                try await group.waitForAll()
            }
            return Task {
                for await _ in gate { break }
                return try await Self.reply(Self.chat(#"{"total_tokens":999}"#)).text
            }
        }
        try await StoryTaskUsage.registering(parent) {
            resume.yield(())
            resume.finish()
            _ = try await delayed.value
            _ = try await Self.reply(Self.chat(#"{"total_tokens":5}"#))
        }
        #expect(StoryTaskUsage.take(parent)?.totalTokens == 8)
        #expect(StoryTaskUsage.take(child)?.totalTokens == 17)
    }

    @Test func overflowAndLocalReparsingNeverFabricateBillableCounts() async throws {
        let id = UUID()
        try await StoryTaskUsage.registering(id) {
            let input = Self.chat(#"{"prompt_tokens":\#(Int.max),"completion_tokens":2}"#)
            var parser = StoryModelSSEParser(format: .json)
            for byte in input.utf8 { _ = try parser.feed(byte) }
            let parsed = try parser.finish()
            #expect(parsed == "合成正文")
            _ = try await Self.reply(input)
            _ = try await Self.reply(Self.chat(#"{"prompt_tokens":1,"completion_tokens":3}"#))
            _ = try await Self.reply(Self.chat(#"{"prompt_tokens":5,"completion_tokens":4}"#))
        }
        let usage = try #require(StoryTaskUsage.take(id))
        #expect(usage.inputTokens == nil && usage.totalTokens == nil && usage.outputTokens == 9 && usage.isPartial)
    }
}
