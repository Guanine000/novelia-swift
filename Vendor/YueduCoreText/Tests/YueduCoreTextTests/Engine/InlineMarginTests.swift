import Testing
import UIKit
@testable import YueduCoreText

/// An inline box's horizontal margins take room on its line (CSS 2.1 §10.3.1) and paint
/// nothing. They were ignored: verse set as `<span class="num">` and `<span class="lin">`
/// with `margin-left: 2em` and `5em` started every line at the left edge.
@Suite("Inline box margins")
@MainActor
struct InlineMarginTests {
    private static let css = "body, p { margin: 0; font-size: 20px; line-height: 30px; }"

    private func layout(_ body: String, css: String = "", width: CGFloat = 300,
                        vertical: Bool = false) async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument) {
        var config = BrowserLayoutConfig(
            renderWidth: width, renderHeight: 400, rootFontSize: 17,
            fontFamilies: [vertical ? "HiraginoSans-W3" : "PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = vertical ? .verticalRTL : .horizontal
        let doc = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>",
                                        cssTexts: [Self.css, css], config: config, imageLoader: nil)
        let pages = try await doc.renderPages(containerSize: CGSize(width: width, height: 400))
        return (pages, doc)
    }

    private func rect(_ text: String, after from: String? = nil,
                      in result: (pages: [PageFragments], doc: BrowserLayoutDocument),
                      sourceLocation: SourceLocation = #_sourceLocation) throws -> CGRect {
        try #require(BrowserLayoutTestSupport.fragment(text, after: from, in: result), sourceLocation: sourceLocation).rect.rawValue
    }

    private func fills(_ pages: [PageFragments]) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: result.append(fill)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        pages.forEach { walk($0.fragments) }
        return result
    }

    @Test("spaces after a box that opens a line are removed; its margin and padding stay")
    func spacesAfterABoxOpeningALineAreRemoved() async throws {
        // CSS Text 3 §4.1.2: collapsible spaces at a line's start are removed, and a box's
        // start edge is no content. The title picture of a chapter set as
        // `<br/> <span class="img0"> <img/> </span>` kept the space after the span's margin.
        let margin = try await layout("<p>aa<br/><span style='margin-left: 20px'> bb</span></p>")
        #expect(abs(try rect("bb", in: margin).minX - 20) < 0.01)
        let padding = try await layout(
            "<p>aa<br/><span style='padding-left: 20px; background: #ccc'> bb</span></p>")
        #expect(abs(try rect("bb", in: padding).minX - 20) < 0.01)
        let fill = try #require(fills(padding.pages).first)
        #expect(abs(fill.rect.rawValue.minX) < 0.01)
        // A space before the box, outside it, goes the same way, and leaves the box where it was.
        let outside = try await layout(
            "<p>aa<br/> <span style='padding-left: 20px; background: #ccc'>bb</span></p>")
        #expect(abs(try rect("bb", in: outside).minX - 20) < 0.01)
        #expect(abs(try #require(fills(outside.pages).first).rect.rawValue.minX) < 0.01)
        let source = padding.doc.lastSourceText as NSString
        let shown = BrowserLayoutTestSupport.allTextFragments(padding.pages)
            .filter { $0.rect.rawValue.minY > 1 }.map { source.substring(with: $0.sourceRange) }.joined()
        #expect(shown == "bb")
    }

    @Test("spaces before a box's end at a line's end are removed; its padding and margin follow the text")
    func spacesBeforeABoxEndingALineAreRemoved() async throws {
        // Measured, WKWebView iOS 27.2 (S024): a centred `<span>centred </span>` with 20px of
        // end padding paints "centred" and the padding, centred as one, with no space between.
        let spaced = try await layout(
            "<p style='text-align: center'><span style='padding-right: 20px; background: #ccc'>bb </span></p>")
        let plain = try await layout(
            "<p style='text-align: center'><span style='padding-right: 20px; background: #ccc'>bb</span></p>")
        let bb = try rect("bb", in: spaced)
        #expect(abs(bb.minX - (try rect("bb", in: plain)).minX) < 0.01)
        let fill = try #require(fills(spaced.pages).first).rect.rawValue
        let plainFill = try #require(fills(plain.pages).first).rect.rawValue
        #expect(abs(fill.minX - plainFill.minX) < 0.01 && abs(fill.width - plainFill.width) < 0.01)
        #expect(abs(fill.minX + fill.maxX - 300) < 0.01)
        let right = try await layout("<p style='text-align: right'><span style='margin-right: 20px'>bb </span></p>")
        let plainRight = try await layout("<p style='text-align: right'><span style='margin-right: 20px'>bb</span></p>")
        #expect(abs(try rect("bb", in: right).minX - (try rect("bb", in: plainRight)).minX) < 0.01)
    }

    @Test("a margin inside text that does not wrap opens no line break")
    func marginInsideNoWrapOpensNoBreak() async throws {
        let laid = try await layout(
            "<p><span style='white-space: nowrap'>甲乙<span style='margin-left: 10px'>丙丁</span></span></p>", width: 60)
        #expect(abs(try rect("丙", in: laid).minY - (try rect("甲", in: laid)).minY) < 0.01)
    }

    @Test("margins place the text where padding of the same size does, and paint nothing")
    func marginsTakeTheRoomPaddingTakes() async throws {
        let margins = try await layout("<p>aa<span style='margin-left: 20px; margin-right: 10px'>bb</span>cc</p>")
        let padding = try await layout("<p>aa<span style='padding-left: 20px; padding-right: 10px'>bb</span>cc</p>")
        let none = try await layout("<p>aa<span>bb</span>cc</p>")
        let aa = try rect("aa", in: margins)
        let bb = try rect("bb", in: margins), cc = try rect("cc", in: margins)
        #expect(abs(bb.minX - aa.maxX - 20) < 0.01)
        #expect(abs(cc.minX - bb.maxX - 10) < 0.01)
        let paddedBB = try rect("bb", in: padding), paddedCC = try rect("cc", in: padding)
        #expect(abs(bb.minX - paddedBB.minX) < 0.01)
        #expect(abs(cc.minX - paddedCC.minX) < 0.01)
        #expect(fills(margins.pages).isEmpty)
        #expect(margins.doc.lastSourceText == none.doc.lastSourceText)
    }

    @Test("a background covers the padding and leaves the margin bare")
    func backgroundLeavesTheMarginBare() async throws {
        let result = try await layout(
            "<p>aa<span style='background-color: #f00; margin: 0 10px 0 16px; padding: 0 4px 0 6px'>bb</span>cc</p>")
        let aa = try rect("aa", in: result), bb = try rect("bb", in: result), cc = try rect("cc", in: result)
        let fill = try #require(fills(result.pages).first).rect.rawValue
        #expect(abs(fill.minX - aa.maxX - 16) < 0.01)
        #expect(abs(bb.minX - fill.minX - 6) < 0.01)
        #expect(abs(fill.maxX - bb.maxX - 4) < 0.01)
        #expect(abs(cc.minX - fill.maxX - 10) < 0.01)
    }

    @Test("the start margin sits on the box's first line only, the end margin on its last")
    func marginsSitOnTheFirstAndLastLines() async throws {
        let words = Array(repeating: "word", count: 24).joined(separator: " ")
        let result = try await layout("<p><span style='margin-left: 40px; margin-right: 30px'>\(words)</span>end</p>")
        let text = BrowserLayoutTestSupport.allTextFragments(result.pages).filter { $0.sourceRange.length > 0 }
        let lines = Dictionary(grouping: text, by: { Int($0.rect.minY.rounded()) }).sorted { $0.key < $1.key }
        #expect(lines.count > 2)
        let starts = lines.map { $0.value.map(\.rect.minX).min() ?? 0 }
        #expect(abs(starts[0] - 40) < 0.01)
        for start in starts.dropFirst() { #expect(start < 0.01) }
        let lastWord = try rect("word", after: Array(repeating: "word", count: 23).joined(separator: " "), in: result)
        let end = try rect("end", in: result)
        #expect(abs(end.minX - lastWord.maxX - 30) < 0.01)
    }

    @Test("verse lines indent and wrap by their margins")
    func verseLinesIndent() async throws {
        let css = "span.num { margin-left: 2em; margin-right: 1em; } span.lin { margin-left: 5em; }"
        let line = "The river kept its counsel through the long dry season of the north,"
        let result = try await layout(
            "<span class='num'>1.1</span><span class='lin'>\(line)</span><br/><span class='lin'>and the herons waited.</span><br/>",
            css: css)
        // The body's font size is 20px.
        let number = try rect("1.1", in: result)
        #expect(abs(number.minX - 40) < 0.01)
        let first = try rect("The", in: result)
        #expect(abs(first.minX - number.maxX - 6 * 20) < 0.01)
        let second = try rect("and", in: result)
        #expect(abs(second.minX - 5 * 20) < 0.01)
    }

    @Test("negative and auto margins take no room")
    func negativeAndAutoMarginsAreZero() async throws {
        let plain = try await layout("<p>aa<span style='padding-left: 1px'>bb</span>cc</p>")
        let negative = try await layout("<p>aa<span style='padding-left: 1px; margin-left: -10px'>bb</span>cc</p>")
        let auto = try await layout("<p>aa<span style='padding-left: 1px; margin-left: auto'>bb</span>cc</p>")
        let expected = try rect("bb", in: plain).minX
        let pulled = try rect("bb", in: negative).minX, automatic = try rect("bb", in: auto).minX
        #expect(abs(pulled - expected) < 0.01)
        #expect(abs(automatic - expected) < 0.01)
    }

    @Test("a shrink-to-fit float is as wide as its line with the margins")
    func shrinkToFitCountsTheMargins() async throws {
        let float = "float: left; background-color: #00f;"
        func width(_ span: String) async throws -> CGFloat {
            let result = try await layout("<div style='\(float)'>\(span)</div><p>after</p>")
            return try #require(fills(result.pages).first).rect.rawValue.width
        }
        let plain = try await width("<span>abc</span>")
        let margin = try await width("<span style='margin-left: 40px; margin-right: 6px'>abc</span>")
        #expect(abs(margin - plain - 46) < 0.5)
    }

    @Test("in vertical text the margins take room down the column")
    func verticalMarginsTakeRoomDownTheColumn() async throws {
        let margins = try await layout("<p>山路<span style='margin-top: 20px'>を</span>登</p>", vertical: true)
        let padding = try await layout("<p>山路<span style='padding-top: 20px'>を</span>登</p>", vertical: true)
        let a = try rect("を", in: margins), b = try rect("を", in: padding)
        #expect(abs(a.minY - b.minY) < 0.01)
        let before = try rect("路", in: margins)
        #expect(abs(before.maxY + 20 - a.minY) < 0.5)
    }

    @Test("a margin inside a word moves to the next line with the word")
    func marginOpensNoBreak() async throws {
        let wide = try await layout("<p>xx foo</p>")
        // Room for "xx foo" and not for the "bar" that follows it.
        let width = try rect("foo", in: wide).maxX + 5
        let result = try await layout("<p style='width: \(width)px'>xx foo<span style='margin-left: 4px'>bar</span></p>")
        let xx = try rect("xx", in: result), foo = try rect("foo", in: result), bar = try rect("bar", in: result)
        #expect(foo.minY > xx.minY + 1)
        #expect(abs(foo.minY - bar.minY) < 0.01)
    }
}
