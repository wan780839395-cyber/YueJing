import Foundation

/// Only preset/worldbook templates are interpreted. Replacement values (including braces, $ and \) are literal.
enum StoryMacroExpander {
    struct Context: Sendable {
        var persona: String = ""
        var lastUserMessage: String = ""
        var lastCharMessage: String = ""
        var lastMessage: String = ""
        var lastMessageId: Int = 0
        var now: Date = Date()
        var group = "", model = "", input = "", idleDuration = ""
        var description = "", personality = "", scenario = "", mesExamples = "", charVersion = "", original = ""
        var lastGenerationTime = ""
        var lastSwipeId: Int = 1
        var isMobile: Bool = true
        var messageSeed: Int = 0
    }

    private static let token = try! NSRegularExpression(
        pattern: #"(?<!\{)\{\{(//[^}]*|random:[^{}]+|[Dd]ate[Tt]ime[Ff]ormat\s+[^{}]+|[Rr]oll\s+[^{}]+|[A-Za-z_][A-Za-z0-9_]*(?:::[^{}]*|:\d*[dD]\d+(?:[+-]\d+)?)?)\}\}(?!\})"#
    )

    static func expand(_ template: String, user: String, character: String, variables: [String: String],
                       remainingBytes: inout Int) throws -> String {
        var mutableVars = variables
        return try expand(template, user: user, character: character, variables: &mutableVars,
                          context: Context(), remainingBytes: &remainingBytes)
    }

    static func expand(_ template: String, user: String, character: String, variables: inout [String: String],
                       context: Context = Context(), remainingBytes: inout Int) throws -> String {
        // Legacy callers supplied a single snapshot, including keys referenced by getglobalvar.
        var globals = variables
        return try expand(template, user: user, character: character, variables: &variables, globalVariables: &globals, context: context, remainingBytes: &remainingBytes)
    }

    static func expand(_ template: String, user: String, character: String, variables: inout [String: String], globalVariables: inout [String: String], context: Context = Context(), remainingBytes: inout Int) throws -> String {
        var current = template
        for pass in 0..<5 {
            var passBudget = pass == 0 ? remainingBytes : max(0, StoryBuffer.maxBytes)
            let beforeBytes = current.utf8.count
            let (next, changed) = try expandOnce(current, user: user, character: character, variables: &variables, globalVariables: &globalVariables, context: context, remainingBytes: &passBudget)
            if pass == 0 {
                remainingBytes = passBudget
            } else {
                let delta = next.utf8.count - beforeBytes
                if delta > 0 {
                    guard delta <= remainingBytes else { throw StoryGenerationError.budget }
                    remainingBytes -= delta
                }
            }
            current = next
            if !changed { break }
        }
        return current
    }

    private static func expandOnce(_ template: String, user: String, character: String, variables: inout [String: String], globalVariables: inout [String: String], context: Context, remainingBytes: inout Int) throws -> (String, Bool) {
        let source = template as NSString
        var end = 0, result = ""
        var trimNextLeading = false
        var didReplace = false

        func append(_ value: String) throws {
            var chunk = value
            if trimNextLeading {
                chunk = String(chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }))
                trimNextLeading = false
            }
            let size = chunk.utf8.count
            guard size <= remainingBytes else { throw StoryGenerationError.budget }
            remainingBytes -= size
            result += chunk
        }

        func trimTrailingWhitespace() {
            while let last = result.last, last == " " || last == "\t" || last == "\r" || last == "\n" {
                let removed = result.removeLast()
                remainingBytes += String(removed).utf8.count
            }
        }

        func readVar(_ key: String, global: Bool) -> String? {
            StoryVariablePath.read(key, in: global ? globalVariables : variables)
        }

        func writeVar(_ value: Any?, at key: String, global: Bool) {
            if global {
                _ = StoryVariablePath.write(value, at: key, in: &globalVariables)
            } else {
                _ = StoryVariablePath.write(value, at: key, in: &variables)
            }
        }

        for match in token.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            let literalRange = NSRange(location: end, length: match.range.location - end)
            if literalRange.length > 0 {
                try append(source.substring(with: literalRange))
            }
            let rawToken = source.substring(with: match.range)
            let body = source.substring(with: match.range(at: 1))

            if body.hasPrefix("//") {
                // SillyTavern comment macro {{// ...}} expands to empty string.
                didReplace = true
                end = NSMaxRange(match.range)
                continue
            }

            let loweredBody = body.lowercased()
            if loweredBody.hasPrefix("random:"), !loweredBody.hasPrefix("random::") {
                let choices = body.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                try append(choices.randomElement() ?? "")
                didReplace = true
                end = NSMaxRange(match.range)
                continue
            }
            if loweredBody.hasPrefix("datetimeformat ") {
                let fmt = String(body.dropFirst("datetimeformat ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                try append(formatDate(context.now, format: fmt.isEmpty ? "yyyy-MM-dd HH:mm" : fmt))
                didReplace = true
                end = NSMaxRange(match.range)
                continue
            }
            if loweredBody.hasPrefix("roll ") {
                let spec = String(loweredBody.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let rolled = try evaluateDice(spec) {
                    try append(rolled)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
                end = NSMaxRange(match.range)
                continue
            }

            let parts = body.components(separatedBy: "::")
            let head = parts[0].lowercased()
            let global = ["getglobalvar", "setglobalvar", "addglobalvar", "incglobalvar", "decglobalvar"].contains(head)
            let beforeLen = result.utf8.count
            switch head {
            case "group": try append(context.group); didReplace = true
            case "model": try append(context.model); didReplace = true
            case "input": try append(context.input); didReplace = true
            case "idle_duration": try append(context.idleDuration); didReplace = true
            case "charifnotgroup": try append(context.group.isEmpty ? character : ""); didReplace = true
            case "description": try append(context.description); didReplace = true
            case "personality": try append(context.personality); didReplace = true
            case "scenario": try append(context.scenario); didReplace = true
            case "mesexamples", "mesexamplesraw": try append(context.mesExamples); didReplace = true
            case "charversion", "char_version": try append(context.charVersion); didReplace = true
            case "original": try append(context.original); didReplace = true
            case "banned": try append(""); didReplace = true
            case "lastgenerationtime": try append(context.lastGenerationTime); didReplace = true
            case "ismobile": try append(context.isMobile ? "true" : "false"); didReplace = true
            case "lastswipeid": try append(String(max(1, context.lastSwipeId))); didReplace = true
            case "user" where parts.count == 1:
                try append(user); didReplace = true
            case "char" where parts.count == 1:
                try append(character); didReplace = true
            case "persona" where parts.count == 1:
                try append(context.persona); didReplace = true
            case "newline" where parts.count == 1:
                try append("\n"); didReplace = true
            case "trim" where parts.count == 1:
                trimTrailingWhitespace()
                trimNextLeading = true
                didReplace = true
            case "lastusermessage" where parts.count == 1:
                try append(context.lastUserMessage); didReplace = true
            case "lastcharmessage" where parts.count == 1:
                try append(context.lastCharMessage); didReplace = true
            case "lastmessage" where parts.count == 1:
                try append(context.lastMessage); didReplace = true
            case "lastmessageid" where parts.count == 1:
                try append(String(context.lastMessageId)); didReplace = true
            case "time" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm")); didReplace = true
            case "date" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd")); didReplace = true
            case "isotime" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm:ss")); didReplace = true
            case "isodate" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd")); didReplace = true
            case "weekday" where parts.count == 1:
                try append(formatDate(context.now, format: "EEEE")); didReplace = true
            case "var" where parts.count == 2 && !parts[1].isEmpty:
                if let val = StoryVariablePath.read(parts[1], in: variables) {
                    try append(val)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "getvar", "getglobalvar", "xbgetvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    try append(readVar(parts[1], global: global) ?? "")
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "setvar", "setglobalvar":
                if parts.count >= 3 && !parts[1].isEmpty {
                    let value = parts.dropFirst(2).joined(separator: "::")
                    let parsed: Any = (try? JSONSerialization.jsonObject(with: Data(value.utf8), options: [])) ?? value
                    writeVar(parsed, at: parts[1], global: global)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "addvar", "addglobalvar":
                if parts.count >= 3 && !parts[1].isEmpty {
                    let delta = parts.dropFirst(2).joined(separator: "::")
                    let current = readVar(parts[1], global: global)
                    let value: String
                    if let lhs = Double(current ?? "0"), let rhs = Double(delta), lhs.isFinite, rhs.isFinite {
                        let sum = lhs + rhs
                        value = (sum.rounded() == sum && abs(sum) < 1e12) ? String(Int(sum)) : String(sum)
                    } else { value = (current ?? "") + delta }
                    writeVar(value, at: parts[1], global: global)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "incvar", "incglobalvar", "decvar", "decglobalvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    let step: Double = head.hasPrefix("inc") ? 1 : -1
                    let current = Double(readVar(parts[1], global: global) ?? "0") ?? 0
                    let next = current + step
                    let formatted = (next.rounded() == next && abs(next) < 1e12) ? String(Int(next)) : String(next)
                    writeVar(formatted, at: parts[1], global: global)
                    try append(formatted)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "random":
                if parts.count >= 2 {
                    try append(parts.dropFirst().randomElement() ?? "")
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "pick":
                if parts.count >= 2 {
                    let choices = Array(parts.dropFirst())
                    let idx = abs(context.messageSeed &+ context.lastMessageId &+ choices.count) % choices.count
                    try append(choices[idx])
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "calc":
                if parts.count >= 2, let evaluated = evaluateCalc(parts.dropFirst().joined(separator: "::")) {
                    try append(evaluated)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "timediff":
                if parts.count >= 3, let diff = evaluateTimeDiff(parts[1], parts[2]) {
                    try append(diff)
                    didReplace = true
                } else {
                    try append(rawToken)
                }
            case "outlet":
                try append("")
                didReplace = true
            default:
                if head.hasPrefix("roll:") {
                    let spec = String(head.dropFirst(5))
                    if let rolled = try evaluateDice(spec) {
                        try append(rolled)
                        didReplace = true
                    } else {
                        throw StoryGenerationError.unsupported
                    }
                } else {
                    // Unknown / future SillyTavern macros remain literal without blocking.
                    try append(rawToken)
                }
            }
            if trimNextLeading && result.utf8.count == beforeLen {
                didReplace = true
            }
            end = NSMaxRange(match.range)
        }
        if end < source.length {
            try append(source.substring(from: end))
        }
        return (result, didReplace)
    }

    private static func evaluateDice(_ spec: String) throws -> String? {
        let cleaned = spec.replacingOccurrences(of: " ", with: "").lowercased()
        var modifier = 0
        var dicePart = cleaned
        if let plus = cleaned.lastIndex(of: "+"), plus > cleaned.startIndex,
           let val = Int(cleaned[cleaned.index(after: plus)...]) {
            modifier = val
            dicePart = String(cleaned[..<plus])
        } else if let minus = cleaned.lastIndex(of: "-"), minus > cleaned.startIndex,
                  let val = Int(cleaned[cleaned.index(after: minus)...]) {
            modifier = -val
            dicePart = String(cleaned[..<minus])
        }
        guard let dIndex = dicePart.firstIndex(of: "d") else { return nil }
        let nStr = String(dicePart[..<dIndex])
        let mStr = String(dicePart[dicePart.index(after: dIndex)...])
        let n = nStr.isEmpty ? 1 : (Int(nStr) ?? -1)
        guard n >= 0, let m = Int(mStr), m > 0 else { return nil }
        var total = modifier
        if m == 1 {
            total += n
        } else {
            for i in 0..<n {
                if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                let (sum, overflow) = total.addingReportingOverflow(Int.random(in: 1...m))
                guard !overflow else { throw StoryGenerationError.unsupported }
                total = sum
            }
        }
        return String(total)
    }

    private static func evaluateCalc(_ raw: String) -> String? {
        let chars = Array(raw.replacingOccurrences(of: " ", with: ""))
        guard !chars.isEmpty else { return nil }
        var idx = 0
        func parseExpr() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while idx < chars.count && (chars[idx] == "+" || chars[idx] == "-") {
                let op = chars[idx]; idx += 1
                guard let rhs = parseTerm() else { return nil }
                lhs = op == "+" ? (lhs + rhs) : (lhs - rhs)
            }
            return lhs
        }
        func parseTerm() -> Double? {
            guard var lhs = parseFactor() else { return nil }
            while idx < chars.count && (chars[idx] == "*" || chars[idx] == "/") {
                let op = chars[idx]; idx += 1
                guard let rhs = parseFactor() else { return nil }
                if op == "/" { guard rhs != 0 else { return nil }; lhs /= rhs }
                else { lhs *= rhs }
            }
            return lhs
        }
        func parseFactor() -> Double? {
            guard idx < chars.count else { return nil }
            if chars[idx] == "-" { idx += 1; return parseFactor().map(-) }
            if chars[idx] == "+" { idx += 1; return parseFactor() }
            if chars[idx] == "(" {
                idx += 1
                guard let inner = parseExpr(), idx < chars.count, chars[idx] == ")" else { return nil }
                idx += 1
                return inner
            }
            let start = idx
            var sawDot = false
            while idx < chars.count && (chars[idx].isNumber || (chars[idx] == "." && !sawDot)) {
                if chars[idx] == "." { sawDot = true }
                idx += 1
            }
            guard idx > start, let val = Double(String(chars[start..<idx])), val.isFinite else { return nil }
            return val
        }
        guard let d = parseExpr(), idx == chars.count, d.isFinite else { return nil }
        return (d.rounded() == d && abs(d) < 1e12) ? String(Int(d)) : String(d)
    }

    private static func evaluateTimeDiff(_ rawA: String, _ rawB: String) -> String? {
        let iso = ISO8601DateFormatter()
        guard let dA = iso.date(from: rawA), let dB = iso.date(from: rawB) else { return nil }
        let seconds = abs(Int(dB.timeIntervalSince(dA)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }

    private static func formatDate(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
