import Foundation

/// A structurally isolated speech block next to ONE proven independent assertion. Never
/// validate text taken from inside the quotation, and never join two fragments across it.
enum StoryBoundedDialogue {
    private static let attribution = try? NSRegularExpression(pattern: #"\A(?:我|阿[\p{Han}]|[甲乙丙丁])(?:说|问)\z"#)
    static func outsideFact(_ narration: String) -> StoryMemoryFact? {
        guard narration.utf8.count <= 8192, let open = narration.range(of: "：“"),
              let close = narration.range(of: "”", range: open.upperBound..<narration.endIndex) else { return nil }
        let speech = narration[open.upperBound..<close.lowerBound]
        guard !speech.isEmpty, let last = speech.last, "。！？!?".contains(last),
              !speech.contains("“"), !speech.contains("”") else { return nil }
        let prefix = narration[..<open.lowerBound]
        let cut = prefix.lastIndex(of: "。").map { narration.index(after: $0) } ?? narration.startIndex
        let speaker = prefix[cut...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard attribution?.firstMatch(in: speaker, range: NSRange(speaker.startIndex..., in: speaker)) != nil else { return nil }
        let before = prefix[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        let after = narration[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard before.isEmpty != after.isEmpty else { return nil }
        let prose = before.isEmpty ? after : before
        guard let facts = StoryMemoryProtocol.localProposal(prose), facts.count == 1,
              facts[0].evidence.utf8.elementsEqual(prose.utf8) else { return nil }
        return facts[0]
    }
}
