import ReaderDomain
import SwiftUI
import Testing
import UIKit
@testable import YueJing

@MainActor
@Suite(.serialized)
struct StoryLongTextRenderingTests {
    private typealias Role = StoryProseRichText.InlineRole

    private struct Probe {
        let text: String
        let roles: [Role]
        let depth: Int
    }

    private func inspect(_ spans: [StoryProseInlineSpan], cursor: Bool, layered: Bool) -> Probe? {
        StoryProseRichText.joined(from: spans, trailingCursor: cursor, layerDialogue: layered,
            run: { Probe(text: $0, roles: [$1], depth: 0) },
            join: { Probe(text: $0.text + $1.text, roles: $0.roles + $1.roles,
                          depth: 1 + max($0.depth, $1.depth)) })
    }

    @Test func denseDialoguePreservesStylesAndCursorInBalancedParagraph() throws {
        let line = "风“来了”止「嗯」*轻*。**灯**。***影***。<inner>等🪶</inner>"
        let turns = 2_049
        let spans = StoryProseInlineParser.parse(String(repeating: line, count: turns))
        let probe = try #require(inspect(spans, cursor: true, layered: true))
        let unit: [Role] = [.narration, .dialogue, .narration, .dialogue, .italic,
                            .narration, .bold, .narration, .boldItalic, .narration, .innerThought]
        let roles = Array(repeating: unit, count: turns).flatMap { $0 } + [.cursor]
        #expect(probe.roles.elementsEqual(roles))
        let expected = String(repeating: "风“来了”止「嗯」轻。灯。影。等🪶", count: turns) + " •"
        #expect(probe.text == expected)
        let maximumDepth = Int.bitWidth - (roles.count - 1).leadingZeroBitCount
        #expect(probe.depth <= maximumDepth)
        let ordinary = try #require(inspect([.plain("风“来了”"), .bold("行")], cursor: false, layered: false))
        #expect(ordinary.roles == [.plain, .bold] && ordinary.text == "风“来了”行")
        #expect(inspect([], cursor: true, layered: true)?.text == " •")

        // Exercise SwiftUI measurement and teardown, not only the structural probe.
        let style = StoryResolvedStyle.resolve(recipe: .standard,
            base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        @MainActor func height(_ count: Int, selectable: Bool = true) -> CGFloat {
            let paragraph = StoryProseParagraphView(paragraph: String(repeating: line, count: count),
                                                     style: style, trailingCursor: true, selectable: selectable)
            let host = UIHostingController(rootView: paragraph)
            return host.sizeThatFits(in: CGSize(width: 330, height: 1_000)).height
        }
        let short = height(1), dense = height(512)
        #expect(short > 0 && dense.isFinite && dense > short)
        let streaming = height(512, selectable: false)
        #expect(streaming.isFinite && streaming > short)
    }

    @Test func longSettingsPreviewsKeepSelectableOriginalText() throws {
        let tail = "末尾🪶"
        let value = "{\"sample\":\"" + String(repeating: "👩🏻‍🎨e\u{301}海", count: 12_000) + tail + "\"}"
        let composed = StoryWorkshopSourceText.Source.text("é")
        let separate = StoryWorkshopSourceText.Source.text("e\u{301}")
        #expect(composed != separate)
        #expect(composed == StoryWorkshopSourceText.Source.text("é"))
        #expect(!StoryLongTextDisclosure.needsPreview("短文"))
        #expect(StoryLongTextDisclosure.needsPreview("春\n夏\n秋\n冬"))
        #expect(!StoryLongTextDisclosure.needsPreview("春\n夏\n秋\n冬", preserveShortLines: true))
        #expect(StoryLongTextDisclosure.needsPreview(value))
        let excerpt = StoryLongTextDisclosure.excerpt(value)
        #expect(excerpt.hasSuffix("…") && value.hasPrefix(String(excerpt.dropLast())))
        #expect(!excerpt.contains(tail))
        let collapsed = UIHostingController(rootView: StoryLongTextDisclosure(title: "样例", text: value, monospaced: true))
        let samePreview = UIHostingController(rootView: StoryLongTextDisclosure(title: "样例", text: excerpt, monospaced: true))
        let viewport = CGSize(width: 330, height: 1_000)
        #expect(collapsed.sizeThatFits(in: viewport) == samePreview.sizeThatFits(in: viewport))

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = UIHostingController(rootView: StoryLongTextView(text: value, monospaced: true))
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        var remaining: [UIView] = [controller.view]
        var content: UITextView?
        while let next = remaining.popLast() {
            if let view = next as? UITextView, view.accessibilityIdentifier == "story.longText.content" {
                content = view
                break
            }
            remaining.append(contentsOf: next.subviews)
        }
        let viewer = try #require(content)
        #expect(viewer.isScrollEnabled && viewer.isSelectable && !viewer.isEditable && viewer.isFindInteractionEnabled)
        #expect(viewer.dataDetectorTypes.isEmpty)
        let fullText: String = viewer.text ?? ""
        try #require(fullText.utf8.elementsEqual(value.utf8))
        let requested = (fullText as NSString).range(of: tail)
        viewer.selectedRange = requested
        #expect(viewer.selectedRange == requested)
    }
}
