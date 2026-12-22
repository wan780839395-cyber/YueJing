import Foundation

extension StoryRegexPipeline {
    public struct Change: Equatable, Sendable {
        /// Both locations and lengths use UTF-16 as required by NSString and JavaScript RegExp.
        public let before: NSRange
        public let after: NSRange
    }
}

extension StoryRegexPipeline.Compiled {
    func changes(from text: String, to output: String) -> [StoryRegexPipeline.Change] {
        let original = text as NSString
        let result = output as NSString
        let full = NSRange(location: 0, length: original.length)
        var changes = [StoryRegexPipeline.Change]()
        switch pattern {
        case .literal(let expression):
            changes = expression.changes(text, template: replacement, trims: trimStrings, result: output) ?? []
        case .native(let expression):
            var delta = 0
            for match in expression.matches(in: text, range: full) {
                let next = pattern.nativeReplacement(expression, match: match, text: text, template: replacement, trims: trimStrings)
                let before = match.range
                let after = NSRange(location: before.location + delta, length: next.utf16.count)
                guard NSMaxRange(after) <= result.length,
                      result.substring(with: after).utf16.elementsEqual(next.utf16) else {
                    changes.removeAll()
                    break
                }
                if !original.substring(with: before).utf16.elementsEqual(next.utf16) {
                    changes.append(.init(before: before, after: after))
                }
                delta += after.length - before.length
            }
        }
        // The renderer's result is authoritative. If tracing a special template cannot
        // reproduce it exactly, show its actual changed span without guessed offsets.
        guard changes.isEmpty else { return changes }
        let shorter = min(original.length, result.length)
        var prefix = 0, suffix = 0
        while prefix < shorter && original.character(at: prefix) == result.character(at: prefix) { prefix += 1 }
        while suffix < shorter - prefix &&
            original.character(at: original.length - 1 - suffix) == result.character(at: result.length - 1 - suffix) {
            suffix += 1
        }
        return [.init(before: NSRange(location: prefix, length: original.length - prefix - suffix),
                      after: NSRange(location: prefix, length: result.length - prefix - suffix))]
    }
}
