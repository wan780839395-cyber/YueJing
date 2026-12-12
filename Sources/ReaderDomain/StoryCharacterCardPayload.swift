import Foundation

/// Reads a narrowly defined, inert script data block. This is not a browser:
/// it never resolves entities, runs scripts, follows a src or opens a URL.
struct StoryCharacterCardPayload {
    typealias Failure = StoryCharacterCardPack.Failure
    private let text: String
    private var cursor: String.Index

    init(html: Data) throws {
        guard let source = String(data: html, encoding: .utf8) else { throw Failure.unreadable }
        text = source
        cursor = source.startIndex
    }

    mutating func read() throws -> [String: Any] {
        var payload: Substring?
        while let opening = text[cursor...].firstIndex(of: "<") {
            try Task.checkCancellation()
            cursor = text.index(after: opening)
            if text[cursor...].hasPrefix("!--") {
                guard let end = text.range(of: "-->", range: cursor..<text.endIndex) else { throw Failure.malformed }
                cursor = end.upperBound
                continue
            }
            guard let first = current else { break }
            if first == "/" || first == "!" || first == "?" {
                try skipTag()
                continue
            }
            guard first.isASCII, first.isLetter else { continue }
            let name = word().lowercased()
            guard ["script", "style", "title", "textarea", "iframe", "template", "noscript"].contains(name) else {
                try skipTag()
                continue
            }
            let fields: [String: String]
            if name == "script" { fields = try attributes() }
            else { fields = [:]; try skipTag() }
            let content = try rawText(until: name)
            guard name == "script", fields["id"] == "payload" else { continue }
            guard payload == nil else { throw Failure.ambiguous }
            guard fields["src"] == nil,
                  fields["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "application/json"
            else { throw Failure.malformed }
            payload = content
        }
        guard let payload else { throw Failure.missing }
        let compact = Data(payload.utf8.filter { $0 != 9 && $0 != 10 && $0 != 13 && $0 != 32 })
        guard !compact.isEmpty, let decoded = Data(base64Encoded: compact),
              String(data: decoded, encoding: .utf8) != nil,
              let object = (try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any],
              object["meta"] is [String: Any] else { throw Failure.malformed }
        return object
    }

    private var current: Character? { cursor < text.endIndex ? text[cursor] : nil }
    private mutating func advance() { cursor = text.index(after: cursor) }
    private mutating func skipWhitespace() {
        while current?.isWhitespace == true { advance() }
    }

    private mutating func word() -> Substring {
        let start = cursor
        while let c = current, !c.isWhitespace, c != "/", c != ">", c != "=" { advance() }
        return text[start..<cursor]
    }

    private mutating func quoted() throws -> Substring {
        guard let quote = current else { throw Failure.malformed }
        advance()
        guard let end = text[cursor...].firstIndex(of: quote) else { throw Failure.malformed }
        let value = text[cursor..<end]
        cursor = text.index(after: end)
        return value
    }

    private mutating func skipTag() throws {
        while let c = current {
            if c == "\"" || c == "'" { _ = try quoted(); continue }
            advance()
            if c == ">" { return }
        }
        throw Failure.malformed
    }

    private mutating func attributes() throws -> [String: String] {
        var result: [String: String] = [:]
        while true {
            skipWhitespace()
            if current == ">" { advance(); return result }
            let key = word().lowercased()
            guard !key.isEmpty, result[key] == nil else { throw Failure.malformed }
            skipWhitespace()
            guard current == "=" else { result[key] = ""; continue }
            advance()
            skipWhitespace()
            if current == "\"" || current == "'" {
                result[key] = String(try quoted())
            } else {
                let start = cursor
                while let c = current, !c.isWhitespace, c != ">" { advance() }
                guard cursor != start else { throw Failure.malformed }
                result[key] = String(text[start..<cursor])
            }
        }
    }

    private mutating func rawText(until name: String) throws -> Substring {
        let start = cursor
        while let match = text.range(of: "</" + name, options: [.caseInsensitive, .literal],
                                     range: cursor..<text.endIndex) {
            cursor = match.upperBound
            skipWhitespace()
            guard current == ">" else { continue }
            advance()
            return text[start..<match.lowerBound]
        }
        throw Failure.malformed
    }
}
