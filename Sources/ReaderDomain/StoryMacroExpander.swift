import CryptoKit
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
        var pickChatID: UUID?
        var outlets: [String: String] = [:], characterNames: [String] = []
        var card: StoryCardFields?
        var summary = "", generationType = "normal"
        var maxContext: Int?, maxResponse: Int?
        var firstIncludedMessageId = 0
        var expandingTemplates: Set<String> = []
    }

    private static let parameterized: Set<String> = [
        "var", "getvar", "getglobalvar", "xbgetvar", "setvar", "setglobalvar", "addvar", "addglobalvar",
        "incvar", "incglobalvar", "decvar", "decglobalvar", "random", "pick", "calc", "timediff", "outlet",
        "deletevar", "deleteglobalvar", "hasvar", "hasglobalvar", "roll", "datetimeformat", "charfirstmessage",
        "newline", "space", "trim", "reverse"
    ]

    private static let conditionMacros: Set<String> = [
        "user", "char", "description", "personality", "scenario", "persona", "ismobile", "input", "summary",
        "group", "groupnotmuted", "notchar", "charifnotgroup", "model", "idle_duration", "idleduration",
        "mesexamples", "mesexamplesraw", "charversion", "char_version", "original", "lastgenerationtime",
        "lastswipeid", "lastusermessage", "lastcharmessage", "lastmessage", "lastchatmessage", "lastmessageid",
        "maxcontext", "maxcontexttokens", "maxresponse", "maxresponsetokens", "maxprompt", "lastgenerationtype",
        "currentswipeid", "allchatrange", "firstincludedmessageid", "charprompt", "charinstruction",
        "chardepthprompt", "charcreatornotes", "charfirstmessage", "noop"
    ]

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
        var locals = variables, globals = globalVariables, available = remainingBytes
        let result = try render(StoryMacroSyntax.aliasText(template), user: user, character: character, variables: &locals,
                                globalVariables: &globals, context: context, remainingBytes: &available)
        variables = locals
        globalVariables = globals
        remainingBytes = available
        return result
    }

    private static func render(_ template: String, user: String, character: String, variables: inout [String: String],
                               globalVariables: inout [String: String], context: Context, remainingBytes: inout Int,
                               pickPath: String = "") throws -> String {
        var parentOffset = 0, argumentIndex = 0
        var sourceHash: SHA256?
        func pickIndex(at offset: Int, count: Int) -> Int {
            if sourceHash == nil {
                let chat = context.pickChatID?.uuidString ?? String(context.messageSeed)
                var hash = SHA256()
                hash.update(data: Data("\(chat)/\(pickPath)/\(template.utf8.count):".utf8))
                hash.update(data: Data(template.utf8))
                sourceHash = hash
            }
            guard var hash = sourceHash else { return 0 }
            hash.update(data: Data("/\(offset)".utf8))
            let value = hash.finalize().prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return Int(value % UInt64(count))
        }

        func literal(_ value: String) -> String {
            guard value.contains("\\") else { return value }
            return value.replacingOccurrences(of: #"\{"#, with: "{").replacingOccurrences(of: #"\}"#, with: "}")
        }

        func argument(_ raw: String) throws -> String {
            argumentIndex += 1
            guard raw.contains("{{") else { return literal(raw) }
            var budget = StoryBuffer.maxBytes
            return try render(raw, user: user, character: character, variables: &variables,
                              globalVariables: &globalVariables, context: context, remainingBytes: &budget,
                              pickPath: "\(pickPath)/\(parentOffset).\(argumentIndex)")
        }

        func referencedTemplate(_ key: String, _ raw: String) throws -> String {
            guard !context.expandingTemplates.contains(key) else { return "" }
            guard raw.contains("{{") || raw.contains("<") else { return raw }
            var nested = context, budget = StoryBuffer.maxBytes
            nested.expandingTemplates.insert(key)
            return try render(StoryMacroSyntax.aliasText(raw), user: user, character: character, variables: &variables,
                              globalVariables: &globalVariables, context: nested, remainingBytes: &budget)
        }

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

        let tags = StoryMacroSyntax.tags(in: template)
        var index = 0
        while index < tags.count {
            let tag = tags[index]
            parentOffset = tag.range.location
            argumentIndex = 0
            let preceding = NSRange(location: end, length: tag.range.location - end)
            if preceding.length > 0 { try append(literal(source.substring(with: preceding))) }
            let rawToken = source.substring(with: tag.range)
            end = NSMaxRange(tag.range)
            index += 1
            var scope: String?
            if let close = tag.end {
                let finish = tags[close].range
                let length = finish.location - end
                if length >= 0 {
                    scope = source.substring(with: NSRange(location: end, length: length))
                    end = NSMaxRange(finish)
                    index = close + 1
                }
            }
            if tag.head == "//" { continue }
            if tag.head == "if", let first = tag.arguments.first,
               let branch = scope ?? (tag.arguments.count == 2 ? tag.arguments[1] : nil) {
                var condition = first
                let invert = condition.hasPrefix("!")
                if invert { condition = String(condition.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }
                if condition.hasPrefix(".") || condition.hasPrefix("$") ||
                    conditionMacros.contains(condition.lowercased()) {
                    condition = "{{" + condition + "}}"
                }
                let selected = StoryMacroSyntax.selectedBranch(branch, when: StoryMacroSyntax.truth(try argument(condition)) != invert)
                try append(StoryMacroSyntax.scope(try argument(selected), preserve: tag.preserve))
                continue
            }
            if let shorthand = StoryMacroSyntax.Shorthand(tag.body) {
                let op = shorthand.operation, key = shorthand.key, global = shorthand.global
                let old = readVar(key, global: global), before = old ?? ""
                let useExisting = (op.hasPrefix("??") && old != nil) || (op.hasPrefix("||") && StoryMacroSyntax.truth(old))
                if op.isEmpty || useExisting { try append(before); continue }
                let rhs = try argument(shorthand.value)
                switch op {
                case "=", "??=", "||=":
                    writeVar(rhs, at: key, global: global)
                    if op != "=" { try append(rhs) }
                case "??", "||": try append(rhs)
                case "==", "!=": try append(String((before == rhs) == (op == "==")))
                case ">", ">=", "<", "<=":
                    guard let a = Double(before), let b = Double(rhs) else { try append("false"); continue }
                    let yes = op == ">" ? a > b : (op == ">=" ? a >= b : (op == "<" ? a < b : a <= b))
                    try append(String(yes))
                default:
                    let increment = op == "++" || op == "--"
                    let delta = increment ? "1" : rhs
                    if let a = Double(old ?? "0"), let b = Double(delta) {
                        let next = a + (op.hasPrefix("-") ? -b : b)
                        guard next.isFinite else { continue }
                        let formatted = Int(exactly: next).map(String.init) ?? String(next)
                        writeVar(formatted, at: key, global: global)
                        if increment { try append(formatted) }
                    } else if op == "+=" { writeVar(before + rhs, at: key, global: global) }
                }
                continue
            }
            let head = tag.head
            if (!tag.arguments.isEmpty || scope != nil) && !parameterized.contains(head) {
                // Unsupported syntax may belong to an extension. Never execute nested
                // argument side effects while returning an opaque tag or scope.
                if head != "banned" && head != "noop" {
                    try append(source.substring(with: NSRange(location: tag.range.location, length: end - tag.range.location)))
                }
                continue
            }
            var parts = [head]
            for item in tag.arguments { parts.append(try argument(item)) }
            if let scope { parts.append(try argument(StoryMacroSyntax.scope(scope, preserve: tag.preserve))) }
            let global = head.hasSuffix("globalvar")
            switch head {
            case "group", "groupnotmuted":
                let members = context.characterNames.isEmpty ? character : context.characterNames.joined(separator: ", ")
                try append(context.group.isEmpty ? members : context.group)
            case "notchar":
                try append(([user] + context.characterNames.filter { $0 != character }).joined(separator: ", "))
            case "model": try append(context.model)
            case "input": try append(context.input)
            case "idle_duration", "idleduration": try append(context.idleDuration)
            case "charifnotgroup":
                let solo = context.characterNames.isEmpty ? context.group.isEmpty : context.characterNames.count == 1
                try append(solo ? character : "")
            case "description": try append(context.description)
            case "personality": try append(referencedTemplate("personality", context.personality))
            case "scenario": try append(referencedTemplate("scenario", context.scenario))
            case "mesexamples", "mesexamplesraw": try append(context.mesExamples)
            case "charversion", "char_version": try append(context.card?.characterVersion ?? context.charVersion)
            case "original": try append(referencedTemplate("original", context.original))
            case "banned": try append("")
            case "lastgenerationtime": try append(context.lastGenerationTime)
            case "ismobile": try append(context.isMobile ? "true" : "false")
            case "lastswipeid": try append(String(max(1, context.lastSwipeId)))
            case "user" where parts.count == 1:
                try append(user)
            case "char" where parts.count == 1:
                try append(character)
            case "persona" where parts.count == 1:
                try append(context.persona)
            case "newline", "space":
                let count = parts.count == 1 ? 1 : Int(parts[1])
                guard let count, count >= 0, parts.count <= 2 else { try append(rawToken); continue }
                guard count <= remainingBytes else { throw StoryGenerationError.budget }
                try append(String(repeating: head == "space" ? " " : "\n", count: count))
            case "trim" where parts.count == 1:
                trimTrailingWhitespace()
                trimNextLeading = true
            case "trim" where scope != nil && parts.count == 2: try append(parts[1])
            case "reverse" where parts.count == 2: try append(String(parts[1].reversed()))
            case "lastusermessage" where parts.count == 1:
                try append(context.lastUserMessage)
            case "lastcharmessage" where parts.count == 1:
                try append(context.lastCharMessage)
            case "lastmessage" where parts.count == 1:
                try append(context.lastMessage)
            case "lastchatmessage" where parts.count == 1:
                let previous = context.lastCharMessage.isEmpty ? context.lastMessage : context.lastCharMessage
                try append(previous.trimmingCharacters(in: .whitespacesAndNewlines))
            case "lastmessageid" where parts.count == 1:
                try append(String(context.lastMessageId))
            case "time" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm"))
            case "date" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd"))
            case "isotime" where parts.count == 1:
                try append(formatDate(context.now, format: "HH:mm"))
            case "isodate" where parts.count == 1:
                try append(formatDate(context.now, format: "yyyy-MM-dd"))
            case "weekday" where parts.count == 1:
                try append(formatDate(context.now, format: "EEEE"))
            case "var" where parts.count == 2 && !parts[1].isEmpty:
                if let val = StoryVariablePath.read(parts[1], in: variables) {
                    try append(val)
                } else {
                    try append(rawToken)
                }
            case "getvar", "getglobalvar", "xbgetvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    try append(readVar(parts[1], global: global) ?? "")
                } else {
                    try append(rawToken)
                }
            case "setvar", "setglobalvar":
                if parts.count >= 3 && !parts[1].isEmpty {
                    let value = parts.dropFirst(2).joined(separator: "::")
                    let parsed: Any = (try? JSONSerialization.jsonObject(with: Data(value.utf8), options: [])) ?? value
                    writeVar(parsed, at: parts[1], global: global)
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
                        guard sum.isFinite else { continue }
                        value = Int(exactly: sum).map(String.init) ?? String(sum)
                    } else { value = (current ?? "") + delta }
                    writeVar(value, at: parts[1], global: global)
                } else {
                    try append(rawToken)
                }
            case "incvar", "incglobalvar", "decvar", "decglobalvar":
                if parts.count == 2 && !parts[1].isEmpty {
                    let step: Double = head.hasPrefix("inc") ? 1 : -1
                    let current = Double(readVar(parts[1], global: global) ?? "0") ?? 0
                    let next = current + step
                    guard next.isFinite else { continue }
                    let formatted = Int(exactly: next).map(String.init) ?? String(next)
                    writeVar(formatted, at: parts[1], global: global)
                    try append(formatted)
                } else {
                    try append(rawToken)
                }
            case "random", "pick":
                let choices = StoryMacroSyntax.choices(Array(parts.dropFirst()))
                guard !choices.isEmpty else { continue }
                if head == "random" { try append(choices.randomElement() ?? "") }
                else { try append(choices[pickIndex(at: tag.range.location, count: choices.count)]) }
            case "calc":
                if parts.count >= 2, let evaluated = evaluateCalc(parts.dropFirst().joined(separator: "::")) {
                    try append(evaluated)
                } else {
                    try append(rawToken)
                }
            case "timediff":
                if parts.count >= 3, let diff = evaluateTimeDiff(parts[1], parts[2]) {
                    try append(diff)
                } else {
                    try append(rawToken)
                }
            case "outlet" where parts.count == 2:
                try append(referencedTemplate("outlet:" + parts[1], context.outlets[parts[1]] ?? ""))
            case "deletevar", "deleteglobalvar":
                if parts.count == 2 { writeVar(nil, at: parts[1], global: global) }
            case "hasvar", "hasglobalvar":
                try append(String(parts.count == 2 && readVar(parts[1], global: global) != nil))
            case "roll" where parts.count == 2:
                try append(evaluateDice(parts[1]) ?? rawToken)
            case "datetimeformat" where parts.count == 2:
                let fmt = parts[1].replacingOccurrences(of: "YYYY", with: "yyyy").replacingOccurrences(of: "DD", with: "dd")
                try append(formatDate(context.now, format: fmt))
            case "maxcontext", "maxcontexttokens": try append(context.maxContext.map(String.init) ?? "")
            case "maxresponse", "maxresponsetokens": try append(context.maxResponse.map(String.init) ?? "")
            case "maxprompt": try append(context.maxContext.map { String(max(0, max(0, $0) - max(0, context.maxResponse ?? 0))) } ?? "")
            case "lastgenerationtype": try append(context.generationType)
            case "currentswipeid": try append(String(max(1, context.lastSwipeId)))
            case "allchatrange": try append("0-\(max(0, context.lastMessageId))")
            case "firstincludedmessageid": try append(String(context.firstIncludedMessageId))
            case "summary": try append(context.summary)
            case "charprompt": try append(context.card?.systemPrompt ?? "")
            case "charinstruction": try append(context.card?.postHistoryInstructions ?? "")
            case "chardepthprompt": try append(context.card?.depthPrompt?.prompt ?? "")
            case "charcreatornotes": try append(context.card?.creatorNotes ?? "")
            case "charfirstmessage":
                let greetings = [context.card?.firstMessage ?? ""] + (context.card?.alternateGreetings ?? [])
                let number = parts.count > 1 ? Int(parts[1]) ?? -1 : 0
                try append(greetings.indices.contains(number) ? greetings[number] : "")
            case "noop": break
            default:
                if parts.count == 1, let value = readVar(tag.body, global: false) { try append(value) }
                else if let close = tag.end {
                    try append(source.substring(with: NSRange(location: tag.range.location, length: NSMaxRange(tags[close].range) - tag.range.location)))
                } else { try append(rawToken) }
            }
        }
        if end < source.length { try append(literal(source.substring(from: end))) }
        return result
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
            let (sum, overflow) = total.addingReportingOverflow(n)
            guard !overflow else { throw StoryGenerationError.unsupported }
            total = sum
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
        return Int(exactly: d).map(String.init) ?? String(d)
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
