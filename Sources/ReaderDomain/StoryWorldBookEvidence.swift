import Foundation

extension StoryWorldBook {
    public struct MatchOrigin: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case opening, currentInput, player, assistant, recursion
            case persona, description, personality, scenario, depthPrompt, creatorNotes
        }
        public let kind: Kind
        public let sequence: Int?
        public let speaker: String?
        public let parentEntry: Int?
        public let parentID: String?
        public let keywordIndex: Int?
        public let isSecondary: Bool
        public let includesSpeaker: Bool
        public let sentence: String
        public let hitInSentence: NSRange
    }

    /// A source exists only during a single scan. Identical phrases from two different
    /// messages must never be attributed by searching the original transcript a second time.
    struct ScanFragment {
        let kind: MatchOrigin.Kind
        let text: String
        var sequence: Int?
        var speaker: String?
        var parentEntry: Int?
        var parentID: String?
    }

    struct ScanText {
        private struct Segment {
            let source: ScanFragment
            let range: NSRange
            let contentStart: Int
        }
        private var segments = [Segment]()
        private(set) var text = ""

        init(_ fragments: [ScanFragment], named: Bool = false, captureOrigins: Bool) {
            var offset = 0
            for (index, source) in fragments.enumerated() {
                if index != 0 { text.append("\n"); offset += 1 }
                var contentStart = offset
                if named, let speaker = source.speaker, !speaker.isEmpty {
                    text.append(speaker + ": ")
                    contentStart += speaker.utf16.count + 2
                }
                text.append(source.text)
                if captureOrigins {
                    let end = text.utf16.count
                    segments.append(.init(source: source, range: NSRange(location: offset, length: end - offset), contentStart: contentStart))
                    offset = end
                }
            }
        }

        func origins(_ spans: [StoryWorldKeywordMatcher.Span]) -> [MatchOrigin] {
            guard !spans.isEmpty else { return [] }
            let combined = text as NSString
            var results: [MatchOrigin] = []
            let breaks = CharacterSet(charactersIn: "。！？!?…\r\n.")
            for span in spans {
                for segment in segments {
                    let source = segment.source
                    let lower = max(segment.range.location, span.range.location)
                    let upper = min(NSMaxRange(segment.range), NSMaxRange(span.range))
                    guard upper > lower || (span.range.length == 0 && upper == lower) else { continue }
                    let includesSpeaker = lower < segment.contentStart
                    let rangeStart = includesSpeaker ? segment.range.location : segment.contentStart
                    let left = NSRange(location: rangeStart, length: lower - rangeStart)
                    let right = NSRange(location: upper, length: NSMaxRange(segment.range) - upper)
                    let prior = combined.rangeOfCharacter(from: breaks, options: .backwards, range: left)
                    let next = combined.rangeOfCharacter(from: breaks, options: [], range: right)
                    let start = prior.location == NSNotFound ? rangeStart : NSMaxRange(prior)
                    let end = next.location == NSNotFound ? NSMaxRange(segment.range) : NSMaxRange(next)
                    let sentence = combined.substring(with: NSRange(location: start, length: end - start))
                    results.append(.init(kind: source.kind, sequence: source.sequence, speaker: source.speaker,
                                         parentEntry: source.parentEntry, parentID: source.parentID,
                                         keywordIndex: span.index, isSecondary: span.secondary,
                                         includesSpeaker: includesSpeaker, sentence: sentence,
                                         hitInSentence: NSRange(location: lower - start, length: upper - lower)))
                }
            }
            return results
        }
    }
}
