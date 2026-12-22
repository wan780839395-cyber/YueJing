import Foundation
import Testing
import TXTCore
@testable import ReaderDomain

struct DerivedTextWindowTests {
    @Test func boundedTextKeepsOriginalOffsetsAcrossChaptersAndEncodings() async throws {
        for encoding in TXTEncoding.allCases {
            let prefix = "第一章 起点\r\n略过。"
            let pieces = [String(repeating: "文", count: 255),
                          (encoding == .gbk ? "字" : "😀") + "！\r\n第二章 终点\r\n",
                          String(repeating: "句。", count: 125), String(repeating: "句。", count: 25) + "尾"]
            let suffix = pieces.joined()
            let bytes = try DerivedBookFixture.bytes(prefix + suffix, encoding: encoding, bom: true)
            let f = try await DerivedBookFixture(bytes: bytes, encoding: encoding); defer { f.remove() }
            let saved = try await f.savedAnchor()
            let reader = try await f.service.openReader(id: f.book.id, budget: DerivedBookFixture.limits(read: 256))
            let source = reader.source
            let start = try DerivedBookFixture.bytes(prefix, encoding: encoding, bom: true).count
            var offset = try await source.utf16Offset(for: RawByteOffset(start)).value
            #expect(offset == prefix.replacingOccurrences(of: "\r\n", with: "\n").utf16.count)
            var joined = ""
            for piece in pieces {
                let units = piece.replacingOccurrences(of: "\r\n", with: "\n").utf16.count
                try #require((1...256).contains(units))
                let expected = try f.document.offsets.rawByteOffset(for: UTF16Offset(offset))
                #expect(try await source.rawByteOffset(for: UTF16Offset(offset)) == expected)
                let range = try UTF16Range(location: UTF16Offset(offset), length: units)
                let part = try await source.text(in: range)
                #expect(part.text.utf16.count == units)
                joined += part.text
                offset += units
            }
            #expect(joined.utf16.elementsEqual(suffix.replacingOccurrences(of: "\r\n", with: "\n").utf16))
            #expect(offset == source.metadata.utf16Count)
            try await reader.close()
            #expect(try await f.store.beginReading(bookID: f.book.id, versionID: f.book.versionID).anchor == saved)
        }
    }

    @Test func cancelledTextReadInsideLongGraphemeNeverLosesScalarBoundaries() async throws {
        let text = "e" + String(repeating: "\u{1D165}", count: 500) + "。尾"
        let f = try await DerivedBookFixture(bytes: Data(text.utf8)); defer { f.remove() }
        let reader = try await f.service.openReader(id: f.book.id, budget: DerivedBookFixture.limits(read: 256))
        let source = reader.source
        await #expect(throws: TXTError.invalidUTF16Boundary(UTF16Offset(256))) {
            try await source.rawByteOffset(for: UTF16Offset(256))
        }
        let next = try UTF16Range(location: UTF16Offset(255), length: 256)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await source.text(in: next)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        var offset = 0, joined = ""
        for length in [255, 256, 256, 236] {
            let range = try UTF16Range(location: UTF16Offset(offset), length: length)
            let raw = try await source.rawByteOffset(for: UTF16Offset(offset))
            #expect(raw.value == joined.utf8.count)
            let part = try await source.text(in: range)
            #expect(part.text.utf16.count == length)
            joined += part.text
            offset += length
        }
        #expect(joined.utf8.elementsEqual(text.utf8))
        try await reader.close()
    }
}
