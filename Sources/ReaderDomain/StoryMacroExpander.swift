import Foundation

/// Only preset templates are interpreted. Replacement values (including braces, $ and \) are literal.
enum StoryMacroExpander {
    private static let token = try! NSRegularExpression(pattern: #"(?<!\{)\{\{(user|char|(?:var|getvar|getglobalvar|xbgetvar)::[^{}:]+|random::[^{}]+|roll:\d+[dD]\d+)\}\}(?!\})"#)

    static func expand(_ template: String, user: String, character: String, variables: [String: String],
                       remainingBytes: inout Int) throws -> String {
        let source = template as NSString
        var end = 0, result = ""
        func append(_ value: String) throws {
            let size = value.utf8.count
            guard size <= remainingBytes else { throw StoryGenerationError.budget }
            remainingBytes -= size
            result += value
        }
        for match in token.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            try append(source.substring(with: NSRange(location: end, length: match.range.location - end)))
            let body = source.substring(with: match.range(at: 1))
            let parts = body.components(separatedBy: "::")
            switch parts[0] {
            case "user": try append(user)
            case "char": try append(character)
            case "var": try append(variables[parts[1]] ?? source.substring(with: match.range))
            case "random": try append(parts.dropFirst().randomElement() ?? "")
            case "getvar", "getglobalvar", "xbgetvar": try append(StoryVariablePath.read(parts[1], in: variables) ?? "")
            default:
                let dice = body.dropFirst(5).lowercased().split(separator: "d")
                guard dice.count == 2, let n = Int(dice[0]), let m = Int(dice[1]), m > 0 else { throw StoryGenerationError.unsupported }
                var total = 0
                if m == 1 { total = n } else {
                    for i in 0..<n {
                        if i.isMultiple(of: 1024) { try Task.checkCancellation() }
                        let (sum, overflow) = total.addingReportingOverflow(Int.random(in: 1...m))
                        guard !overflow else { throw StoryGenerationError.unsupported }
                        total = sum
                    }
                }
                try append(String(total))
            }
            end = NSMaxRange(match.range)
        }
        try append(source.substring(from: end))
        return result
    }
}
