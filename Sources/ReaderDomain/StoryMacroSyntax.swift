import Foundation

/// Parses source delimiters before substitution. In particular a replacement containing
/// "{{setvar…}}" is data, never a second pass over the original person's input.
struct StoryMacroSyntax {
    struct Tag {
        let range: NSRange
        let body: String
        let head: String
        let arguments: [String]
        let preserve: Bool
        var end: Int?

        init(range: NSRange, raw: String) {
            self.range = range
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            preserve = value.first == "#"
            let text = preserve ? String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : value
            body = text
            if text.hasPrefix("//") {
                head = text == "///" ? "///" : "//"
                arguments = []
                return
            }
            if text.first == "/" {
                head = "/" + text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                arguments = []
                return
            }
            let name = text.prefix { !$0.isWhitespace && $0 != ":" }
            let operation = name.lowercased()
            head = operation
            let rest = text.dropFirst(name.count).drop(while: \.isWhitespace)
            let assignment = ["setvar", "setglobalvar", "addvar", "addglobalvar"].contains(operation)
            if rest.hasPrefix("::") {
                arguments = StoryMacroSyntax.split(String(rest.dropFirst(2)), keepRemainder: assignment)
            } else if rest.first == ":" {
                arguments = [String(rest.dropFirst())]
            } else if !rest.isEmpty && (assignment || operation == "if" || operation == "random" || operation == "pick") {
                arguments = StoryMacroSyntax.split(String(rest), keepRemainder: assignment)
            } else { arguments = rest.isEmpty ? [] : [String(rest)] }
        }
    }

    private static let braces = try! NSRegularExpression(pattern: #"\\.|["{}]"#)
    private static let separators = try! NSRegularExpression(pattern: #"\{\{|\}\}|::"#)
    private static let aliases = try! NSRegularExpression(pattern: #"(?i)<(user|char|bot|group|charifnotgroup)>"#)

    static func aliasText(_ template: String) -> String {
        guard template.contains("<") else { return template }
        let text = template as NSString, result = NSMutableString(string: template)
        for match in aliases.matches(in: template, range: NSRange(location: 0, length: text.length)).reversed() {
            let name = text.substring(with: match.range(at: 1)).lowercased()
            result.replaceCharacters(in: match.range, with: "{{" + (name == "bot" ? "char" : name) + "}}")
        }
        return result as String
    }

    /// Separators inside a nested token are not argument boundaries of its parent.
    private static func split(_ text: String, keepRemainder: Bool) -> [String] {
        let source = text as NSString
        var args = [String](), level = 0, start = 0
        for m in separators.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            switch source.character(at: m.range.location) {
            case 123: level += 1
            case 125: level = max(0, level - 1)
            default:
                if level == 0 {
                    args.append(source.substring(with: NSRange(location: start, length: m.range.location - start)).trimmingCharacters(in: .whitespacesAndNewlines))
                    start = NSMaxRange(m.range)
                    if keepRemainder {
                        args.append(source.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines))
                        return args
                    }
                }
            }
        }
        args.append(source.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines))
        return args
    }

    private struct Frame {
        let start: Int
        var objectDepth = 0
        var quoted = false
    }

    static func tags(in template: String) -> [Tag] {
        guard template.contains("{{") else { return [] }
        let source = template as NSString
        var tags = [Tag](), stack = [Frame](), next = 0
        // In a nested JSON assignment consecutive closing object braces must not
        // prematurely end the enclosing macro. Nested macros remain valid in strings.
        for mark in braces.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            let offset = mark.range.location
            guard offset >= next else { continue }
            let char = source.character(at: offset)
            let pair = offset + 1 < source.length && source.character(at: offset + 1) == char
            if char == 123 && pair {
                stack.append(Frame(start: offset))
                next = offset + 2
                continue
            }
            guard !stack.isEmpty else { continue }
            let last = stack.count - 1
            if char == 34, stack[last].objectDepth > 0 {
                stack[last].quoted.toggle()
            } else if !stack[last].quoted {
                if char == 123 { stack[last].objectDepth += 1 }
                if char == 125 {
                    if stack[last].objectDepth > 0 { stack[last].objectDepth -= 1 }
                    else if pair {
                        let start = stack.removeLast().start
                        next = offset + 2
                        if stack.isEmpty {
                            let raw = source.substring(with: NSRange(location: start + 2, length: offset - start - 2))
                            tags.append(Tag(range: NSRange(location: start, length: next - start), raw: raw))
                        }
                    }
                }
            }
        }
        var pending: [String: [Int]] = [:]
        for index in tags.indices {
            let name = tags[index].head
            if name == "///" || (name.hasPrefix("/") && name != "//") {
                if let start = pending[String(name.dropFirst())]?.popLast() { tags[start].end = index }
            } else if (name == "if" && tags[index].arguments.count == 1) || tags[index].body == "//" ||
                (["setvar", "setglobalvar", "addvar", "addglobalvar"].contains(name) && tags[index].arguments.count == 1) ||
                (name != "//" && name != "if" && tags[index].arguments.isEmpty) {
                pending[name, default: []].append(index)
            }
        }
        return tags
    }

    /// The same conditional payload can be inline or scoped. An else inside a
    /// nested scope (including a block comment) belongs to that scope.
    static func selectedBranch(_ content: String, when truth: Bool) -> String {
        guard content.contains("{{") else { return truth ? content : "" }
        let source = content as NSString, tokens = tags(in: content)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.head == "else" {
                return truth ? source.substring(to: token.range.location) : source.substring(from: NSMaxRange(token.range))
            }
            index = (token.end ?? index) + 1
        }
        return truth ? content : ""
    }

    /// Multiple arguments are already choices. Legacy single arguments may use
    /// comma separators, escaped commas, or a single colon before a "::" list.
    static func choices(_ values: [String]) -> [String] {
        guard values.count == 1, let value = values.first else { return values }
        if value.contains("::") {
            return value.components(separatedBy: "::").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        var choices = [String](), segment = ""
        for char in value {
            if char == "," && segment.last == "\\" {
                segment.removeLast()
                segment.append(char)
            } else if char == "," {
                choices.append(segment.trimmingCharacters(in: .whitespacesAndNewlines))
                segment = ""
            } else { segment.append(char) }
        }
        choices.append(segment.trimmingCharacters(in: .whitespacesAndNewlines))
        return choices
    }

    static func scope(_ value: String, preserve: Bool) -> String {
        if preserve { return value }
        var lines = value.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { lines.removeLast() }
        let content = lines.drop(while: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        let indent = content.filter { !$0.isEmpty }.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        return content.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func truth(_ value: String?) -> Bool {
        !["", "0", "false", "off", "no"].contains(value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
    }

    struct Shorthand {
        let key: String
        let global: Bool
        let operation: String
        let value: String

        private static let pattern = try! NSRegularExpression(
            pattern: #"(?s)^([.$])([\p{L}_][\p{L}\p{N}_-]*?(?:\.[\p{L}\p{N}_-]+?)*?)\s*(?:(\|\|=|\?\?=|\|\||\?\?|\+\+|--|\+=|-=|==|!=|>=|<=|>|<|=)\s*(.*))?$"#
        )

        init?(_ body: String) {
            guard body.first == "." || body.first == "$" else { return nil }
            let source = body as NSString
            guard let match = Self.pattern.firstMatch(in: body, range: NSRange(location: 0, length: source.length)) else { return nil }
            global = body.first == "$"
            key = source.substring(with: match.range(at: 2))
            operation = match.range(at: 3).location == NSNotFound ? "" : source.substring(with: match.range(at: 3))
            value = match.range(at: 4).location == NSNotFound ? "" : source.substring(with: match.range(at: 4))
        }
    }
}
