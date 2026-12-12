import Foundation
import SwiftUI
import Testing
@testable import YueJing

@MainActor
struct BookSearchExcerptTests {
    @Test func highlightKeepsLiteralUTF16AndCompleteGraphemes() {
        let sample = "甲🧑🏽‍🚀e\u{301}é乙"
        let source = sample as NSString
        for whole in ["🧑🏽‍🚀", "e\u{301}", "é", "乙"] {
            let expected = source.range(of: whole, options: .literal)
            #expect(BookSearchExcerpt.ranges(in: sample, query: whole) == [expected])
        }
        for partial in ["🧑", "🚀", "🏽", "e", "\u{301}", "\u{200D}"] {
            #expect(BookSearchExcerpt.ranges(in: sample, query: partial).isEmpty)
        }
        let rendered = BookSearchExcerpt.highlighted(sample, query: "e\u{301}", color: .yellow)
        #expect(String(rendered.characters).utf16.elementsEqual(sample.utf16))
        let marked = rendered.runs.filter { $0.backgroundColor == Color.yellow }
        #expect(marked.count == 1)
        for run in marked {
            #expect(String(rendered[run.range].characters).utf16.elementsEqual("e\u{301}".utf16))
        }
    }

    @Test func excerptMarksRepeatedLiteralMatchesWithoutChangingTheSnippet() {
        let text = "…甲.*甲.*🔖甲.*"
        let result = BookSearchExcerpt.ranges(in: text, query: " \n.* ")
        #expect(result == [NSRange(location: 2, length: 2), NSRange(location: 5, length: 2),
                           NSRange(location: 10, length: 2)])
        #expect(BookSearchExcerpt.ranges(in: "aaaaa", query: "aa") == [
            NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)
        ])
        #expect(BookSearchExcerpt.ranges(in: text, query: " \n ").isEmpty)
        let rendered = BookSearchExcerpt.highlighted(text, query: ".*", color: .yellow)
        #expect(String(rendered.characters).utf16.elementsEqual(text.utf16))
        #expect(rendered.runs.filter { $0.backgroundColor == Color.yellow }.count == 3)
    }
}
