import Testing
import UIKit
@testable import YueduCoreText

/// `text-orientation` down a vertical line, against WKWebView (iOS 27.2): 「NHK AB12」 in
/// PingFang SC at 17px is 81.4 long `mixed`, 136 `upright` (each character, the space too,
/// one em); 「NHK AB12漢字」 is 115.4 `sideways`, its two ideographs lying on their side.
@Suite("text-orientation") @MainActor
struct TextOrientationTests {
    /// How far 「乙」 starts below where 「甲」 ends, across a span set by `css`.
    private func extent(_ css: String, _ text: String = "NHK AB12") async throws -> CGFloat {
        var config = BrowserLayoutConfig()
        config.writingMode = .verticalRTL
        config.renderWidth = 366; config.renderHeight = 776
        config.rootFontSize = 17
        let document = HTMLLayoutDocument(html: "<p>甲<span class='o'>\(text)</span>乙</p>",
            css: ["p{margin:0;line-height:1.75;font-family:'PingFang SC'} .o{\(css)}"], configuration: config)
        #expect(document.capabilities().supported, "\(css)")
        let session = try document.makePageSession()
        try await session.finish()
        let page = try #require(session.completedPages.first)
        let list = DisplayListBuilder.build(for: page, sourceText: session.sourceText)
        let source = session.sourceText as NSString
        let before = try #require(list.selectionRects(for: source.range(of: "甲")).first)
        let after = try #require(list.selectionRects(for: source.range(of: "乙")).first)
        return after.minY - before.maxY
    }

    @Test("`mixed` lays Latin letters on their side")
    func mixed() async throws {
        let length = try await extent("")
        #expect(abs(length - 81.4) < 0.5, "\(length)")
    }

    @Test("`upright` stands every character, its spellings too")
    func upright() async throws {
        for css in ["text-orientation:upright", "-webkit-text-orientation:upright", "-epub-text-orientation:upright",
                    "text-orientation:upright} .o{text-orientation:bogus", "text-orientation:upright;text-orientation:bogus"] {
            let length = try await extent(css)
            #expect(abs(length - 136) < 0.5, "\(css): \(length)")
        }
    }

    @Test("`sideways` lays ideographs on their side too")
    func sideways() async throws {
        let length = try await extent("text-orientation:sideways", "NHK AB12漢字")
        #expect(abs(length - 115.4) < 0.5, "\(length)")
    }

    @Test("`sideways-right` is `sideways` only under a prefixed spelling, as WebKit reads it")
    func earlierDraft() async throws {
        // 「NHK AB12漢字」: 115.4 with its ideographs on their side, 115.4 standing too, so
        // the ideographs' sides tell: 漢 on its side is lowered onto the column's centre.
        let dropped = try await extent("text-orientation:sideways-right")
        #expect(abs(dropped - 81.4) < 0.5, "\(dropped)")
        for css in ["-webkit-text-orientation:sideways-right", "-epub-text-orientation:sideways-right"] {
            #expect(try await turns("漢", css), "\(css)")
        }
        #expect(try await !turns("漢", "-webkit-text-orientation:vertical-right"))
        #expect(try await !turns("漢", "text-orientation:sideways-right"))
    }

    /// Whether `character` in a span set by `css` lies on its side (no vertical forms).
    private func turns(_ character: String, _ css: String, inside markup: String? = nil) async throws -> Bool {
        var config = BrowserLayoutConfig()
        config.writingMode = .verticalRTL
        config.renderWidth = 366; config.renderHeight = 776
        config.rootFontSize = 17
        let document = HTMLLayoutDocument(html: "<p>甲<span class='o'>\(markup ?? character)</span>乙</p>",
            css: ["p{margin:0;font-family:'PingFang SC'} .o{\(css)}"], configuration: config)
        let session = try document.makePageSession()
        try await session.finish()
        let list = DisplayListBuilder.build(for: try #require(session.completedPages.first), sourceText: session.sourceText)
        let location = (session.sourceText as NSString).range(of: character).location
        for case .text(let item) in list.items where NSLocationInRange(location, item.sourceRange) {
            let text = item.attributedText
            let index = location - item.sourceRange.location
            guard index < text.length else { continue }
            return text.attribute(kCTVerticalFormsAttributeName as NSAttributedString.Key, at: index, effectiveRange: nil) as? Bool != true
        }
        Issue.record("no text item holds \(character)")
        return false
    }

    @Test("A combining mark after a run is turned with its base")
    func combiningMarkFollowsItsBase() throws {
        let font = try #require(UIFont(name: "PingFangSC-Regular", size: 17))
        func laid(_ text: String, sideways: Int) -> NSMutableAttributedString {
            let attributed = NSMutableAttributedString(string: text, attributes: [.font: font])
            attributed.addAttribute(InlineLayout.textOrientationKey, value: CSSTextOrientation.sideways.rawValue,
                                    range: NSRange(location: 0, length: sideways))
            InlineLayout.applyVerticalOrientation(to: attributed)
            return attributed
        }
        let forms = kCTVerticalFormsAttributeName as NSAttributedString.Key
        // A sideways A, then U+0301 outside its span: both lie on their side, centred once.
        let marked = laid("A\u{0301}字", sideways: 1)
        let alone = laid("A字", sideways: 1)
        #expect(marked.attribute(forms, at: 1, effectiveRange: nil) as? Bool != true)
        let offset = { (text: NSAttributedString, at: Int) in
            (text.attribute(.baselineOffset, at: at, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0 }
        #expect(offset(marked, 0) == offset(alone, 0) && offset(marked, 1) == offset(alone, 0),
                "\(offset(marked, 0)) \(offset(marked, 1)) \(offset(alone, 0))")
        #expect(marked.attribute(forms, at: 2, effectiveRange: nil) as? Bool == true)
    }

    @Test("An inline-block is as long as its upright text")
    func inlineBlock() async throws {
        let length = try await extent("display:inline-block;text-orientation:upright")
        #expect(abs(length - 136) < 0.5, "\(length)")
    }

    @Test("A ruby lays its text on its side under `sideways`")
    func ruby() async throws {
        #expect(try await turns("漢", "text-orientation:sideways", inside: "<ruby>漢<rt>かん</rt></ruby>"))
        #expect(try await !turns("漢", "", inside: "<ruby>漢<rt>かん</rt></ruby>"))
    }

    @Test("Inherited, and `initial` is `mixed`")
    func inherited() async throws {
        let inside = try await extent("text-orientation:upright", "<span>NHK AB12</span>")
        #expect(abs(inside - 136) < 0.5, "\(inside)")
        let reset = try await extent("text-orientation:upright", "<span style='text-orientation:initial'>NHK AB12</span>")
        #expect(abs(reset - 81.4) < 0.5, "\(reset)")
        // No user-agent value to go back to: `revert` takes the parent's, as `unset` does, not
        // the author's upright.
        let reverted = try await extent("} .o .u{text-orientation:upright",
                                        "<span class='u' style='text-orientation:revert'>NHK AB12</span>")
        #expect(abs(reverted - 81.4) < 0.5, "\(reverted)")
    }
}
