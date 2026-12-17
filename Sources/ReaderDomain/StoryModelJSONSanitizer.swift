import Foundation

/// RFC 8259–faithful sanitizer for JSON returned by auxiliary/summary/director models.
/// Escapes raw unescaped control characters (`\n`, `\r`, `\t`, `< 0x20`) that some models
/// emit inside JSON string literals, and extracts the first balanced JSON container without
/// letting trailing prose after a closing fence corrupt parsing. Valid JSON is unchanged.
enum StoryModelJSONSanitizer {
    /// Escape raw ASCII control characters (< 0x20) only when they appear inside a JSON string literal.
    /// Characters outside string literals and already-escaped sequences are preserved verbatim.
    static func escapeControlCharactersInStrings(_ json: String) -> String {
        var needsFix = false
        var scanInString = false
        var scanEscaped = false
        for byte in json.utf8 {
            if scanInString {
                if scanEscaped {
                    scanEscaped = false
                } else if byte == 0x5C { // '\'
                    scanEscaped = true
                } else if byte == 0x22 { // '"'
                    scanInString = false
                } else if byte < 0x20 {
                    needsFix = true
                    break
                }
            } else if byte == 0x22 {
                scanInString = true
            }
        }
        guard needsFix else { return json }

        var output = Data()
        output.reserveCapacity(json.utf8.count + 16)
        var inString = false
        var escaped = false
        for byte in json.utf8 {
            if inString {
                if escaped {
                    output.append(byte)
                    escaped = false
                } else if byte == 0x5C {
                    output.append(byte)
                    escaped = true
                } else if byte == 0x22 {
                    output.append(byte)
                    inString = false
                } else if byte < 0x20 {
                    switch byte {
                    case 0x0A:
                        output.append(0x5C); output.append(0x6E) // \n
                    case 0x0D:
                        output.append(0x5C); output.append(0x72) // \r
                    case 0x09:
                        output.append(0x5C); output.append(0x74) // \t
                    case 0x08:
                        output.append(0x5C); output.append(0x62) // \b
                    case 0x0C:
                        output.append(0x5C); output.append(0x66) // \f
                    default:
                        let hex = String(format: "\\u%04x", byte)
                        output.append(contentsOf: hex.utf8)
                    }
                } else {
                    output.append(byte)
                }
            } else {
                output.append(byte)
                if byte == 0x22 {
                    inString = true
                }
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// Extract the first fenced ```json / ``` block if present, tolerating trailing prose after the closing fence.
    static func fencedBody(in text: String) -> String? {
        guard let openRange = text.range(of: "```") else { return nil }
        let afterOpen = text[openRange.upperBound...]
        guard let newline = afterOpen.firstIndex(of: "\n") else { return nil }
        let header = afterOpen[..<newline].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard header.isEmpty || header == "json" else { return nil }
        let contentStart = afterOpen.index(after: newline)
        let rest = afterOpen[contentStart...]
        guard let closeRange = rest.range(of: "```") else { return nil }
        let body = rest[..<closeRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    /// Extract the first complete balanced JSON container (`{...}` or `[...]`), respecting JSON string escapes.
    static func extractBalanced(from text: String, open: Character, close: Character) -> String? {
        guard let start = text.firstIndex(of: open) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        for index in text[start...].indices {
            let char = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == open {
                depth += 1
            } else if char == close {
                depth -= 1
                if depth == 0 {
                    return String(text[start...index])
                }
            }
        }
        return nil
    }

    /// Extract a JSON object or array from a model reply (preferring fenced JSON, then balanced container)
    /// and escape any raw unescaped control characters inside string literals.
    static func sanitizedContainer(from reply: String, open: Character, close: Character) -> String? {
        if let fenced = fencedBody(in: reply),
           let extracted = extractBalanced(from: fenced, open: open, close: close) {
            return escapeControlCharactersInStrings(extracted)
        }
        guard let extracted = extractBalanced(from: reply, open: open, close: close) else { return nil }
        return escapeControlCharactersInStrings(extracted)
    }
}
