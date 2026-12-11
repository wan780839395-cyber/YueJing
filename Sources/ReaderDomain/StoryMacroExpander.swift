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
    }

    private static let token = try! NSRegularExpression(
        pattern: #"(?<!\{)\{\{(//[^}]*|random:[^}]+|[A-Za-z_][A-Za-z0-9_]*(?:::[^}]*|:\d+[dD]\d+)?)\}\}(?!\})"#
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
        let source = template as NSString
        var end = 0, result = ""
        var trimNextLeading = false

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

        for match in token.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            let literalRange = NSRange(location: end, length: match.range.location - end)
            if literalRange.length > 0 {
                try append(source.substring(with: literalRange))
            }
            let rawToken = source.substring(with: match.range)
            let body = source.substring(with: match.range(at: 1))

            if body.hasPrefix("//") {
                // SillyTavern comment macro {{// ...}} expands to empty string.
                end = NSMaxRange(match.range)
                continue
            }

            let parts = body.components(separatedBy: "::")
            let head = parts[0].lowercased()

            if body.lowercased().hasPrefix("random:"), !body.lowercased().hasPrefix("random::") {
                let choices = body.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                try append(choices.randomElement() ?? ""); end = NSMaxRange(match.range); continue
            }
            let global = ["getglobalvar", "setglobalvar", "addglobalvar", "incglobalvar", "decglobalvar"].contains(head)
            switch head {
            case "group": try append(context.group)
            case "model": try append(context.model)
            case "input": try append(context.input)
            case "idle_duration": try append(context.idleDuration)
            case "charifnotgroup": try append(context.group.isEmpty ? character : "")
            case "user" where parts.count == 1:
                try append(user)
            case "char" where parts.count == 1:
                try append(character)
            case "persona" where parts.count == 1:
                try append(context.persona)
            case "newline" where parts.count == 1:
                try append("\n")
            case "trim" where parts.count == 1:
                trimTrailingWhitespace()
                trimNextLeading = true
            case "lastusermessage" where parts.count == 1:
                try append(context.lastUserMessage)
            case "lastcharmessage" where parts.count == 1:
                try append(context.lastCharMessage)
            case "lastmessage" where parts.count == 1:
                try append(context.lastMessage)
            case "lastmessageid" where parts.count == 1:
                try append(String(context.lastMessageId))
            case "time" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm"))
            case "date" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd"))
            case "isotime" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm:ss"))
            case "isodate" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd"))
            case "weekday" where parts.count == 1:
                try append(formatDate(context.now, format: "EEEE"))
            case "var" where parts.count == 2 && !parts[1].isEmpty:
                try append(variables[parts[1]] ?? rawToken)
            case "getvar", "getglobalvar", "xbgetvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    try append(StoryVariablePath.read(parts[1], in: global ? globalVariables : variables) ?? "")
                } else {
                    try append(rawToken)
                }
            case "setvar", "setglobalvar":
                if parts.count >= 3 && !parts[1].isEmpty {
                    let value = parts.dropFirst(2).joined(separator: "::")
                    if global { globalVariables[parts[1]] = value } else { variables[parts[1]] = value }
                } else {
                    try append(rawToken)
                }
            case "addvar", "addglobalvar":
                if parts.count >= 3 && !parts[1].isEmpty {
                    let delta = parts.dropFirst(2).joined(separator: "::")
                    let current = (global ? globalVariables : variables)[parts[1]]
                    let value: String
                    if let lhs = Double(current ?? "0"), let rhs = Double(delta), lhs.isFinite, rhs.isFinite {
                        let sum = lhs + rhs
                        value = (sum.rounded() == sum && abs(sum) < 1e12) ? String(Int(sum)) : String(sum)
                    } else { value = (current ?? "") + delta }
                    if global { globalVariables[parts[1]] = value } else { variables[parts[1]] = value }
                } else {
                    try append(rawToken)
                }
            case "incvar", "incglobalvar", "decvar", "decglobalvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    let step: Double = head.hasPrefix("inc") ? 1 : -1
                    let current = Double((global ? globalVariables : variables)[parts[1]] ?? "0") ?? 0
                    let next = current + step
                    let formatted = (next.rounded() == next && abs(next) < 1e12) ? String(Int(next)) : String(next)
                    if global { globalVariables[parts[1]] = formatted } else { variables[parts[1]] = formatted }
                    try append(formatted)
                } else {
                    try append(rawToken)
                }
            case "random", "pick":
                if parts.count >= 2 {
                    try append(parts.dropFirst().randomElement() ?? "")
                } else {
                    try append(rawToken)
                }
            default:
                if head.hasPrefix("roll:") {
                    let dice = head.dropFirst(5).split(separator: "d")
                    guard dice.count == 2, let n = Int(dice[0]), let m = Int(dice[1]), m > 0 else {
                        throw StoryGenerationError.unsupported
                    }
                    var total = 0
                    if m == 1 {
                        total = n
                    } else {
                        for i in 0..<n {
                            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                            let (sum, overflow) = total.addingReportingOverflow(Int.random(in: 1...m))
                            guard !overflow else { throw StoryGenerationError.unsupported }
                            total = sum
                        }
                    }
                    try append(String(total))
                } else {
                    // Unknown / future SillyTavern macros remain literal without blocking.
                    try append(rawToken)
                }
            }
            end = NSMaxRange(match.range)
        }
        if end < source.length {
            try append(source.substring(from: end))
        }
        return result
    }

    private static func formatDate(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
