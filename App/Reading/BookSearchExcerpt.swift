import Foundation
import SwiftUI

/// These UTF-16 ranges belong to the already-rendered snippet only. A snippet
/// may contain several matches, and neither it nor these indices is an anchor.
enum BookSearchExcerpt {
    static func ranges(in text: String, query: String) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !needle.isEmpty else { return [] }
        let source = text as NSString
        var boundaries = Set(text.indices.map { $0.utf16Offset(in: text) })
        boundaries.insert(source.length)
        var cursor = 0
        var matches: [NSRange] = []
        while cursor < source.length {
            let found = source.range(of: needle, options: .literal,
                                     range: NSRange(location: cursor, length: source.length - cursor))
            guard found.location != NSNotFound, found.length > 0 else { break }
            if boundaries.contains(found.location), boundaries.contains(NSMaxRange(found)),
               source.rangeOfComposedCharacterSequences(for: found) == found {
                matches.append(found)
                cursor = NSMaxRange(found)
            } else {
                cursor = NSMaxRange(source.rangeOfComposedCharacterSequence(at: found.location))
            }
        }
        return matches
    }

    static func highlighted(_ text: String, query: String, color: Color) -> AttributedString {
        let source = text as NSString
        var result = AttributedString()
        var previous = 0
        for range in ranges(in: text, query: query) {
            let prefix = NSRange(location: previous, length: range.location - previous)
            result.append(AttributedString(source.substring(with: prefix)))
            var match = AttributedString(source.substring(with: range))
            match.backgroundColor = color
            match.inlinePresentationIntent = .stronglyEmphasized
            result.append(match)
            previous = NSMaxRange(range)
        }
        result.append(AttributedString(source.substring(from: previous)))
        return result
    }
}
