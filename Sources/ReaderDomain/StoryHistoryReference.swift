import Foundation

/// The reference shown during review is the exact excerpt chosen for this
/// request. The original turn stays reachable even if it fell out of history.
public struct StoryHistoryReference: Sendable, Equatable, Identifiable {
    public enum Origin: String, Sendable {
        case summary = "已存摘要"
        case narration = "回复正文"
        case player = "玩家原话"
    }

    public let sequence: Int
    public let origin: Origin
    public let excerpt: String
    public var id: Int { sequence }

    var formatted: String {
        let qualifier = origin == .player ? "【当时的玩家发言】" : ""
        return "第\(sequence)幕：\(qualifier)\(excerpt)"
    }
}

/// The built-in on-device embedding is inexpensive. Choose a passage from
/// the entire turn before ranking, rather than indexing only its first line.
/// Half-overlap keeps a phrase on a window boundary together. Reuse the
/// user-selected window for local excerpts only.
struct StoryHistoryPassageSearch {
    private let query: StoryDocumentSearch
    private let size: Int

    init(query: String, size: Int) {
        self.query = StoryDocumentSearch(query: query, limit: nil)
        self.size = size
    }

    func best(sequence: Int, sources: [(StoryHistoryReference.Origin, String)]) throws -> (StoryHistoryReference, Double)? {
        guard size > 0 else { throw StoryDataBankError.invalidSize }
        var winner: (StoryHistoryReference, Double)?
        for (origin, text) in sources where !text.isEmpty {
            var lower = text.startIndex
            let step = max(1, size / 2)
            while lower < text.endIndex {
                try Task.checkCancellation()
                let upper = text.index(lower, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
                let snippet = text[lower..<upper].trimmingCharacters(in: .whitespacesAndNewlines)
                if !snippet.isEmpty {
                    let score = query.similarity(to: snippet)
                    if winner == nil || score > (winner?.1 ?? 0) {
                        winner = (.init(sequence: sequence, origin: origin, excerpt: snippet), score)
                    }
                }
                if upper == text.endIndex { break }
                lower = text.index(lower, offsetBy: step)
            }
        }
        return winner
    }
}
