import CoreGraphics
import CoreText
import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import YueduCoreText

/// A forced break ends its line (CSS Text 3 §5.1), whatever CoreText suggests.
@MainActor
struct ForcedBreakTests {
    @Test("a line never runs past a forced break when a language run ends after it")
    func breakerEndsLineAtForcedBreak() {
        let font = UIFont.systemFont(ofSize: 17)
        let tagged: [NSAttributedString.Key: Any] = [.font: font, kCTLanguageAttributeName as NSAttributedString.Key: "he"]
        let text = NSMutableAttributedString(string: "\n\n ", attributes: tagged)
        text.append(NSAttributedString(string: "\u{FFFC}", attributes: [.font: font]))
        text.append(NSAttributedString(string: " \nabc", attributes: tagged))
        let lines = CoreTextLineBreaker().breakLines(attributed: text, maxWidth: 300)
        #expect(lines.map(\.range.location) == [0, 1, 2, 6])
    }

    @Test("CR LF stays on one line, and a break at the line's end is left alone")
    func forcedBreakLengths() {
        #expect(CoreTextLineBreaker.endingAtForcedBreak(4, in: "a\r\nb" as NSString, from: 0) == 3)
        #expect(CoreTextLineBreaker.endingAtForcedBreak(3, in: "ab\nc" as NSString, from: 0) == 3)
        #expect(CoreTextLineBreaker.endingAtForcedBreak(3, in: "a\u{2028}bc" as NSString, from: 0) == 2)
        #expect(CoreTextLineBreaker.endingAtForcedBreak(2, in: "x\nab" as NSString, from: 2) == 2)
    }

    @Test("two <br/> before a picture in a document with a language take two lines")
    func leadingBreaksBeforePictureInTaggedDocument() async throws {
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 250, height: 100), color: .gray)
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        config.lineHeight = 1.5
        let document = BrowserLayoutDocument(
            html: "<html lang=\"he\"><body><div>\n<br /><br />\n<img src=\"a.png\"/>\n<br />\nהוצאת הליקון</div></body></html>",
            cssTexts: ["body { margin: 0 }"], config: config, imageLoader: { _ in image })
        let pages = try await document.renderPages(containerSize: CGSize(width: 366, height: 800))
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(pages).first)
        #expect(abs(picture.rect.minY - 51) < 0.5)
    }
}
