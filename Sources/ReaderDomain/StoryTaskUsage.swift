import Foundation

/// Only service counters. A missing field remains unknown, even when two other
/// numbers appear to permit subtraction. In particular, a Gemini total may
/// include work outside of the visible candidates.
public struct StoryTaskUsage: Equatable, Codable, Sendable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let totalTokens: Int?
    public let isPartial: Bool

    /// The previous parser treated any non-null usage value as a present
    /// metadata packet. Decoding counters must never change packet acceptance.
    struct Report: Decodable {
        private enum Key: String, CodingKey {
            case prompt_tokens, completion_tokens, total_tokens, input_tokens, output_tokens
            case promptTokenCount, candidatesTokenCount, totalTokenCount
        }

        let input, output, total: Int?

        init(from decoder: Decoder) {
            let fields = try? decoder.container(keyedBy: Key.self)
            func count(_ key: Key) -> Int? {
                guard let fields, let value = try? fields.decode(Int.self, forKey: key), value >= 0 else { return nil }
                return value
            }
            input = count(.prompt_tokens) ?? count(.input_tokens) ?? count(.promptTokenCount)
            output = count(.completion_tokens) ?? count(.output_tokens) ?? count(.candidatesTokenCount)
            total = count(.total_tokens) ?? count(.totalTokenCount)
        }

        /// SSE packets are snapshots of the same response. A later count
        /// replaces a previous count. A missing key adds no new information.
        func updating(_ old: StoryTaskUsage?) -> StoryTaskUsage? {
            guard input != nil || output != nil || total != nil else { return old }
            func latest(_ incoming: Int?, _ previous: Int?) -> Int? {
                if let incoming { return incoming }
                return previous
            }
            return .init(inputTokens: latest(input, old?.inputTokens),
                         outputTokens: latest(output, old?.outputTokens),
                         totalTokens: latest(total, old?.totalTokens), isPartial: false)
        }
    }

    private struct Counter {
        var value: Int?
        var missing = false
        var overflow = false

        mutating func add(_ count: Int?) {
            guard let count else { missing = true; return }
            guard !overflow else { return }
            let sum = (value ?? 0).addingReportingOverflow(count)
            overflow = sum.overflow
            value = overflow ? nil : sum.partialValue
        }

        var partial: Bool { overflow || (missing && value != nil) }
    }

    private struct Sum {
        var input = Counter()
        var output = Counter()
        var total = Counter()

        mutating func add(_ report: StoryTaskUsage?) {
            input.add(report?.inputTokens)
            output.add(report?.outputTokens)
            total.add(report?.totalTokens)
        }

        var usage: StoryTaskUsage? {
            guard input.value != nil || output.value != nil || total.value != nil else { return nil }
            return .init(inputTokens: input.value, outputTokens: output.value, totalTokens: total.value,
                         isPartial: input.partial || output.partial || total.partial)
        }
    }

    /// This lock protects only counters and opaque identifiers, and is never
    /// held across a suspension. A fresh registration on each attempt prevents
    /// late unstructured child tasks from writing to a later retry.
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var active: [UUID: UUID] = [:]
        private var sums: [UUID: Sum] = [:]

        func begin(_ id: UUID) -> UUID {
            let token = UUID()
            lock.withLock { active[token] = id }
            return token
        }

        func end(_ token: UUID) {
            lock.withLock { _ = active.removeValue(forKey: token) }
        }

        func add(_ usage: StoryTaskUsage?, token: UUID) {
            lock.withLock {
                guard let id = active[token] else { return }
                sums[id, default: .init()].add(usage)
            }
        }

        func take(_ id: UUID) -> StoryTaskUsage? {
            lock.withLock { sums.removeValue(forKey: id)?.usage }
        }
    }

    @TaskLocal private static var registration: UUID?
    private static let ledger = Ledger()

    static func registering<T: Sendable>(_ id: UUID, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let token = ledger.begin(id)
        defer { ledger.end(token) }
        return try await $registration.withValue(token, operation: operation)
    }

    /// Only the transport calls this, once per parsed network response. Parser
    /// probes and replays of the same bytes in plugin hosts never charge a task.
    static func received(_ usage: StoryTaskUsage?) {
        if let registration { ledger.add(usage, token: registration) }
    }

    /// Drain once on task completion, cancellation or failure, after all its
    /// tool rounds and retry attempts have left their registered scopes.
    static func take(_ id: UUID) -> StoryTaskUsage? { ledger.take(id) }
}
