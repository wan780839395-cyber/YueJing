import Foundation

/// Only preset templates are interpreted. Replacement values (including braces, $ and \) are literal.
enum StoryMacroExpander {
    private static let token = try! NSRegularExpression(pattern: #"(?<!\{)\{\{(user|char|var::([^{}:\s]{1,128}))\}\}(?!\})"#)

    static func hasUnsupportedMacro(_ template: String) -> Bool {
        let rest = token.stringByReplacingMatches(in: template, range: NSRange(template.startIndex..., in: template), withTemplate: "_")
        return rest.range(of: #"\{\{|\}\}|<(?:user|char|bot|group)>"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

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
            switch source.substring(with: match.range(at: 1)) {
            case "user": try append(user)
            case "char": try append(character)
            default: try append(variables[source.substring(with: match.range(at: 2))] ?? source.substring(with: match.range))
            }
            end = NSMaxRange(match.range)
        }
        try append(source.substring(from: end))
        return result
    }
}
