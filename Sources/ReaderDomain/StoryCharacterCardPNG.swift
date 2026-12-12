import Foundation
import zlib

/// PNG metadata only. Do not decode, re-encode, resize or flatten any image frames.
enum StoryCharacterCardPNG {
    static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    static let textTypes: Set<String> = ["tEXt", "iTXt", "zTXt"]

    struct Chunk {
        let type: String
        let range: Range<Int>
        let payload: Range<Int>
    }

    private static func invalid() -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid PNG structure or checksum."))
    }

    private static func checksum(_ data: Data, _ range: Range<Int>) -> UInt32 {
        let offset = range.lowerBound - data.startIndex
        return data.withUnsafeBytes { buffer in
            let start = buffer.bindMemory(to: Bytef.self).baseAddress?.advanced(by: offset)
            return UInt32(truncatingIfNeeded: crc32(0, start, uInt(range.count)))
        }
    }

    static func inspect(_ source: Data, each visit: (Chunk) throws -> Void) throws {
        guard source.starts(with: signature) else { throw invalid() }
        var cursor = source.startIndex + signature.count
        var header = false, image = false
        while cursor < source.endIndex {
            try Task.checkCancellation()
            guard source.endIndex - cursor >= 12 else { throw invalid() }
            let length = source[cursor..<cursor + 4].reduce(0) { ($0 << 8) | Int($1) }
            // PNG lengths use the non-negative 31-bit range even on a 64-bit device.
            guard length <= Int(Int32.max), length <= source.endIndex - cursor - 12 else { throw invalid() }
            let type = String(decoding: source[cursor + 4..<cursor + 8], as: UTF8.self)
            let end = cursor + 8 + length
            let expected = source[end..<end + 4].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
            guard checksum(source, cursor + 4..<end) == expected else { throw invalid() }
            if !header {
                guard type == "IHDR", length == 13 else { throw invalid() }
                header = true
            } else if type == "IHDR" { throw invalid() }
            if type == "IDAT", length > 0 { image = true }
            if type == "IEND" {
                guard image, length == 0, end + 4 == source.endIndex else { throw invalid() }
            }
            try visit(.init(type: type, range: cursor..<end + 4, payload: cursor + 8..<end))
            if type == "IEND" { return }
            cursor = end + 4
        }
        throw invalid()
    }

    static func embedding(_ json: Data, version: String, in source: Data) throws -> Data {
        let encoded = json.base64EncodedData()
        var output = Data(signature)
        func appendNumber(_ number: UInt32) {
            var value = number.bigEndian
            withUnsafeBytes(of: &value) { output.append(contentsOf: $0) }
        }
        func appendCard(_ key: String) throws {
            let length = key.utf8.count + 1 + encoded.count
            guard length <= Int(Int32.max) else { throw StoryCharacterCardExportError.invalidOutput }
            appendNumber(UInt32(length))
            let start = output.endIndex
            output.append(contentsOf: "tEXt".utf8)
            output.append(contentsOf: key.utf8)
            output.append(0)
            output.append(encoded)
            let crc = checksum(output, start..<output.endIndex)
            appendNumber(crc)
        }
        try inspect(source) { chunk in
            // Remove all previous text carriers (including alternate copies and
            // compressed variants), plus EXIF. Never ship a stale card beside the new one.
            if textTypes.contains(chunk.type) || chunk.type == "eXIf" { return }
            if chunk.type == "IEND" {
                try appendCard("chara")
                if version == "V3" { try appendCard("ccv3") }
            }
            output.append(source[chunk.range])
        }
        try Task.checkCancellation()
        // Recheck the actual carrier and both embedded copies before publication.
        var expected = version == "V3" ? Set(["chara", "ccv3"]) : Set(["chara"])
        try inspect(output) { chunk in
            guard chunk.type == "tEXt" else { return }
            let bytes = output[chunk.payload]
            guard let nul = bytes.firstIndex(of: 0),
                  expected.remove(String(decoding: bytes[..<nul], as: UTF8.self)) != nil,
                  bytes[(nul + 1)...].elementsEqual(encoded) else { throw StoryCharacterCardExportError.invalidOutput }
        }
        guard expected.isEmpty else { throw StoryCharacterCardExportError.invalidOutput }
        return output
    }
}

public extension StoryTavernCardParser {
    /// Check the carrier alone. A plain PNG need not contain any card metadata.
    static func validatePNGStructure(_ data: Data) throws {
        try StoryCharacterCardPNG.inspect(data) { _ in }
    }
}
