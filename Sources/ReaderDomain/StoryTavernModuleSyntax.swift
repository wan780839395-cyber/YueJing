import Foundation

/// Keep only import/export candidates in JavaScript code. A flat regex over
/// a minified bundle loses its place at quotes inside regex literals or nested
/// templates. A later URL can then hide everything after its "//".
/// No extension source is evaluated. Keep UTF-16 positions for JS and NSString.
enum StoryTavernModuleSyntax {
    private static let beforeExpression: Set<String> = [
        "return", "throw", "yield", "case", "delete", "void", "typeof",
        "new", "in", "instanceof", "await", "else", "do", "default"
    ]
    // A slash after the condition of an if/loop starts a new statement.
    // A slash after a call or a parenthesized value denotes division.
    private enum Parenthesis { case expression, control, iteration }

    static func code(in text: String, candidates: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        scan(text, candidates: candidates, literal: false)
    }

    /// A complete tag must be inside a single quoted string or a fixed
    /// segment of a template. Interpolations, regexes and comments do not
    /// authorize extra package downloads.
    static func literalMarkup(in text: String, candidates: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        scan(text, candidates: candidates, literal: true)
    }

    private static func scan(_ text: String, candidates: [NSTextCheckingResult],
                             literal: Bool) -> [NSTextCheckingResult] {
        guard !candidates.isEmpty else { return [] }
        let units = Array(text.utf16)
        var accepted: [NSTextCheckingResult] = []
        var index = 0, candidate = 0
        var parentheses: [Parenthesis] = []
        var nextParenthesis = Parenthesis.expression
        var statementBraces: [Bool] = []
        var expectsBody = false
        var templateBraces: [Int] = []
        var template = false, operand = true, property = false
        var templateStart = 0

        func acceptSegment(_ start: Int, _ end: Int) {
            guard literal else { return }
            while candidate < candidates.count, candidates[candidate].range.location < end {
                let match = candidates[candidate]
                if match.range.location >= start, NSMaxRange(match.range) <= end { accepted.append(match) }
                candidate += 1
            }
        }

        func isLineEnd(_ c: UInt16) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }
        func isWord(_ c: UInt16) -> Bool {
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 36 ||
                (c >= 128 && !isLineEnd(c) && c != 0xfeff && c != 0xa0)
        }
        func regexEnd(after slash: Int) -> Int? {
            var i = slash + 1, inSet = false
            while i < units.count, !isLineEnd(units[i]) {
                switch units[i] {
                case 92: i += 1 // escape
                case 91: inSet = true
                case 93: inSet = false
                case 47 where !inSet: return i + 1
                default: break
                }
                i += 1
            }
            return nil
        }

        while index < units.count, candidate < candidates.count {
            while !(literal && template), candidate < candidates.count, candidates[candidate].range.location <= index {
                let match = candidates[candidate]
                if !literal, match.range.location == index, !template, !property { accepted.append(match) }
                candidate += 1
            }
            let c = units[index]
            let next: UInt16 = index + 1 < units.count ? units[index + 1] : 0
            index += 1
            if template {
                if c == 92 { index += 1 }
                else if c == 96 {
                    acceptSegment(templateStart, index - 1)
                    template = false
                    operand = false
                }
                else if c == 36, next == 123 { // Begin code inside a template interpolation.
                    acceptSegment(templateStart, index - 1)
                    templateBraces.append(statementBraces.count)
                    index += 1
                    template = false
                    operand = true
                }
                continue
            }
            if c <= 32 || isLineEnd(c) || c == 0xfeff || c == 0xa0 { continue }
            if c == 47, next == 47 {
                while index < units.count, !isLineEnd(units[index]) { index += 1 }
                continue
            }
            if c == 47, next == 42 {
                index += 1
                while index + 1 < units.count, units[index] != 42 || units[index + 1] != 47 { index += 1 }
                index += 2
                continue
            }
            // Trivia between the keyword and its head/body does not end it.
            let member = property, head = nextParenthesis, body = expectsBody
            property = false
            nextParenthesis = .expression
            expectsBody = false
            switch c {
            case 34, 39: // quoted literal
                let start = index
                while index < units.count {
                    let ch = units[index]
                    index += 1
                    if ch == c { acceptSegment(start, index - 1); break }
                    if isLineEnd(ch) { break }
                    if ch == 92, index < units.count {
                        if units[index] == 13, index + 1 < units.count, units[index + 1] == 10 { index += 1 }
                        index += 1
                    }
                }
                operand = false
            case 96: template = true; templateStart = index
            case 47 where operand:
                if let end = regexEnd(after: index - 1) { index = end; operand = false }
            case 40: // (
                parentheses.append(head)
                operand = true
            case 41: // )
                let closed = parentheses.popLast() ?? .expression
                expectsBody = closed != .expression
                operand = expectsBody
            case 123: // {
                statementBraces.append(body)
                operand = true
            case 125: // }
                if templateBraces.last == statementBraces.count {
                    templateBraces.removeLast()
                    template = true
                    templateStart = index
                    operand = false
                } else {
                    operand = statementBraces.popLast() ?? false
                }
            case 93: operand = false // ]
            case 46 where next == 46 && index + 1 < units.count && units[index + 1] == 46:
                index += 2 // Spread starts an expression, not a member name.
                operand = true
            case 46: property = true; operand = false
            case 43, 45:
                if next == c { index += 1 } else { operand = true } // postfix ++ / --
            default:
                if isWord(c) {
                    let start = index - 1
                    while index < units.count, isWord(units[index]) { index += 1 }
                    if member { operand = false; continue }
                    let word = String(decoding: units[start..<index], as: UTF16.self)
                    switch word {
                    case "if", "while", "with", "switch", "catch":
                        nextParenthesis = .control
                        expectsBody = word == "catch" // Optional catch binding.
                    case "for": nextParenthesis = .iteration
                    case "await" where head == .iteration: nextParenthesis = .iteration
                    case "else", "do", "try", "finally": expectsBody = true
                    default: break
                    }
                    // Outside for-of, "of" can itself be the dividend.
                    operand = word == "of" ? (!operand && parentheses.last == .iteration) : beforeExpression.contains(word)
                } else { operand = true }
            }
        }
        return accepted
    }
}
