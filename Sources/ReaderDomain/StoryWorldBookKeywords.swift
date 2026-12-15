import Foundation
import JavaScriptCore

/// Request-local cache. Only the same fixed RegExp factory used by display rules is evaluated.
/// Keywords remain data arguments and an invalid /literal/ never becomes a plain-text match.
final class StoryWorldKeywordMatcher {
    private var factory: JSValue?
    private var literals = [String: StoryRegexPipeline.Literal]()
    private var failed = Set<String>()

    struct Span {
        let index: Int?
        let secondary: Bool
        let range: NSRange
    }

    struct Match {
        var indices: [Int] = []
        var score: Int?
        var failure: StoryWorldBook.MatchEvidence.Reason = .noMatch
        var spans: [Span] = []
    }

    private func matchRange(_ raw: String, in text: String, using trigger: StoryWorldBook.Triggers) -> NSRange? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if key.first == "/", let end = key.lastIndex(of: "/"), end > key.startIndex {
            if failed.contains(key) { return nil }
            if let literal = literals[key] { return literal.firstMatch(text) }
            if factory == nil { factory = JSContext()?.evaluateScript(StoryRegexPipeline.Literal.factorySource) }
            let body = String(key[key.index(after: key.startIndex)..<end])
            let flags = String(key[key.index(after: end)...])
            guard let factory, let literal = StoryRegexPipeline.Literal(factory: factory, body: body, flags: flags) else {
                failed.insert(key)
                return nil
            }
            literals[key] = literal
            return literal.firstMatch(text)
        }
        var options: String.CompareOptions = trigger.caseSensitive == true ? [] : [.caseInsensitive]
        if trigger.matchWholeWords == true && !key.contains(" ") {
            options.insert(.regularExpression)
            let literal = NSRegularExpression.escapedPattern(for: key)
            return text.range(of: #"(?<!\w)"# + literal + #"(?!\w)"#, options: options).map { NSRange($0, in: text) }
        }
        return text.range(of: key, options: options).map { NSRange($0, in: text) }
    }

    func match(_ entry: StoryWorldBook.Entry, text: String, captureOrigins: Bool) -> Match {
        var match = Match()
        for (index, key) in entry.keywords.enumerated() {
            guard let range = matchRange(key, in: text, using: entry.triggers) else { continue }
            match.indices.append(index)
            if captureOrigins { match.spans.append(.init(index: index, secondary: false, range: range)) }
        }
        let native = entry.pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        if captureOrigins, let native { match.spans.append(.init(index: nil, secondary: false, range: native.range)) }
        let count = match.indices.count + (native == nil ? 0 : 1)
        guard count > 0 else {
            if entry.keywords.contains(where: { failed.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                match.failure = .invalidRegex
            }
            return match
        }
        match.score = count
        guard entry.selective else { return match }
        var total = 0, hits = 0
        for (index, key) in entry.secondaryKeywords.enumerated() {
            // ST counts an empty slot as a non-match, including for AND ALL.
            // Handwritten and legacy native books ignore empty keywords.
            if entry.triggers.messageDepth != true && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            total += 1
            guard let range = matchRange(key, in: text, using: entry.triggers) else { continue }
            hits += 1
            if captureOrigins { match.spans.append(.init(index: index, secondary: true, range: range)) }
        }
        guard total > 0 else { return match }
        switch entry.selectiveLogic {
        case 1: match.score = hits < total ? count : nil
        case 2: match.score = hits == 0 ? count : nil
        case 3: match.score = hits == total ? count + hits : nil
        default: match.score = hits > 0 ? count + hits : nil
        }
        let invalid = entry.secondaryKeywords.contains { failed.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        match.failure = invalid ? .invalidRegex : .secondary
        return match
    }
}
