import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// What admission reports as laid out with less than its CSS asks is laid out all the same:
/// a host with no other engine to hand a chapter to shows every character of it, in source
/// order. Each case is a construct admission reports; laid out without the check, it must
/// not throw, and every character of its source text must reach a text fragment.
@MainActor
struct DegradedLayoutTests {
    struct Case: Sendable, CustomStringConvertible {
        let name: String
        let body: String
        var css = ""
        var mode: ReaderWritingMode = .horizontal
        var description: String { name }
    }

    nonisolated private static let vertical = "html { writing-mode: vertical-rl }"

    nonisolated static let cases: [Case] = [
        Case(name: "fixed", body: "<p>前</p><div style='position:fixed;top:0;right:0'>固定</div><p>後</p>"),
        Case(name: "sticky", body: "<p>前</p><div style='position:sticky;top:0'>黏住</div><p>後</p>"),
        Case(name: "absolute in a static block", body: "<div><div style='position:absolute;top:0;left:0'>絕對</div></div><p>後</p>"),
        Case(name: "absolute by percentage", body: "<div style='position:relative'><div style='position:absolute;top:10%;left:0'>百分</div></div><p>後</p>"),
        Case(name: "grid", body: "<div style='display:grid;grid-template-columns:1fr 1fr'><div>甲</div><div>乙</div><div>丙</div></div>"),
        Case(name: "flex row-reverse", body: "<div style='display:flex;flex-direction:row-reverse'><div>甲</div><div>乙</div></div>"),
        Case(name: "flex order", body: "<div style='display:flex'><div style='order:2'>甲</div><div style='order:1'>乙</div></div>"),
        Case(name: "min() margin", body: "<p style='margin-left:min(10px,5%)'>計算</p>"),
        Case(name: "clamp() font size", body: "<p style='font-size:clamp(12px,4vw,30px)'>字級</p>"),
        Case(name: "a float in a float", body: "<div style='float:left;width:50%'><div style='float:right'>內</div>外</div><p>本文</p>"),
        Case(name: "hanging text-indent", body: "<p style='text-indent:2em hanging'>縮排第一行</p>"),
        Case(name: "each-line text-indent", body: "<p style='text-indent:2em each-line'>第一行<br/>第二行</p>"),
        Case(name: "an inside list marker", body: "<ul style='list-style-position:inside'><li>項目</li></ul>"),
        Case(name: "MathML", body: "<p>式<math><mi>x</mi><mo>+</mo><mn>1</mn></math>後</p>"),
        Case(name: "vector SVG", body: "<svg width='100' height='40'><text x='0' y='20'>向量</text></svg><p>後</p>"),
        Case(name: "a vertical block in horizontal text", body: "<p>橫</p><div style='writing-mode:vertical-rl'>直排</div><p>後</p>"),
        Case(name: "a horizontal block in vertical text", body: "<p>縦</p><div style='writing-mode:horizontal-tb'>横組み</div><p>後</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "vertical-lr", body: "<div style='writing-mode:vertical-lr'>左から</div>", css: vertical, mode: .verticalRTL),
        Case(name: "vector SVG in vertical text", body: "<p>前</p><svg width='100' height='40'><text x='0' y='20'>向量</text></svg><p>後</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "a video in a ruby in vertical text", body: "<p><ruby>映<video src='a.mp4'></video><rt>えい</rt></ruby>後</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "a ruby that combines upright", body: "<p><ruby style='text-combine-upright:all'>12<rt>じゅうに</rt></ruby>月</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "an rtc before an rt", body: "<p><ruby>漢<rtc>注</rtc><rt>かん</rt></ruby>後</p>"),
        Case(name: "an rtc before an rt in vertical text", body: "<p><ruby>漢<rtc>注</rtc><rt>かん</rt></ruby>後</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "an inner ruby with text after its reading", body: "<p><ruby><ruby>甲<rt>a</rt>乙</ruby><rt>b</rt></ruby>丙</p>"),
        Case(name: "three rubies deep", body: "<p><ruby><ruby><ruby>甲<rt>a</rt></ruby><rt>b</rt></ruby><rt>c</rt></ruby>後</p>"),
        Case(name: "a block ruby", body: "<p><ruby style='display:block'>漢字<rt>かんじ</rt></ruby>後</p>"),
        Case(name: "a ruby with no rt", body: "<p><ruby>漢字</ruby>後</p>"),
        Case(name: "a ruby with an empty rt", body: "<p><ruby>漢字<rt></rt></ruby>後</p>"),
        Case(name: "rp around a reading", body: "<p><ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp><rtc>注</rtc><rt>x</rt></ruby>後</p>"),
        Case(name: "a third table inside", body: "<table><tr><td><table><tr><td><table><tr><td>三層</td></tr></table></td></tr></table></td></tr></table><p>後</p>"),
        Case(name: "a third table inside in vertical text", body: "<table><tr><td><table><tr><td><table><tr><td>三層</td></tr></table></td></tr></table></td></tr></table><p>後</p>",
             css: vertical, mode: .verticalRTL),
        Case(name: "a picture as a cell", body: "<table><tr><img src='a.png' style='display:table-cell'/><td>格</td></tr></table>"),
        Case(name: "a body laid out as a table", body: "<div style='display:table-row'><div style='display:table-cell'>列</div></div>",
             css: "body { display: table }"),
    ]

    @Test(arguments: cases)
    func everyCharacterIsLaidOut(_ c: Case) async throws {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 500, rootFontSize: 17,
                                         fontFamilies: ["PingFangTC-Regular"], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        config.writingMode = c.mode
        let html = "<html lang='zh-Hant'><body>\(c.body)</body></html>"
        let scan = BrowserLayoutCapabilityScanner.scan(html: html, cssTexts: [c.css], writingMode: c.mode)
        #expect(!scan.supported, "\(c.name): admission no longer reports it; move it to a test of its own")
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 20), color: .gray)
        let document = BrowserLayoutDocument(html: html, cssTexts: [c.css], config: config, imageLoader: { _ in image })
        let pages = try await document.renderPages(containerSize: CGSize(width: 300, height: 500))
        let source = document.lastSourceText as NSString
        var drawn = IndexSet()
        for fragment in BrowserLayoutTestSupport.allTextFragments(pages) where fragment.sourceRange.length > 0 {
            drawn.insert(integersIn: fragment.sourceRange.location..<NSMaxRange(fragment.sourceRange))
        }
        var missing = ""
        for index in 0..<source.length where !drawn.contains(index) {
            let character = source.substring(with: NSRange(location: index, length: 1))
            if character.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || character == "\u{FFFC}" { continue }
            missing += character
        }
        #expect(source.length > 0, "\(c.name)")
        #expect(missing.isEmpty, "\(c.name): not drawn \(missing)")
    }

    private static func layout(_ body: String, css: String = "", mode: ReaderWritingMode = .horizontal)
        async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument) {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 500, rootFontSize: 20,
                                         fontFamilies: ["PingFangTC-Regular"], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        config.writingMode = mode
        let document = BrowserLayoutDocument(html: "<html lang='ja'><body>\(body)</body></html>",
                                             cssTexts: ["body { margin: 0 } p { margin: 0 }", css], config: config)
        return (try await document.renderPages(containerSize: CGSize(width: 300, height: 500)), document)
    }

    /// A ruby the layout cannot set as ruby is the inline element it is: its base text holds
    /// the source text, an `rp` shows nothing and a reading follows its base in its own
    /// small type, holding none, as a ruby's reading never does.
    @Test func aRubyItCannotSetRunsOnTheLine() async throws {
        let result = try await Self.layout("<p><ruby>漢<rp>(</rp><rtc>注</rtc><rt>かん</rt><rp>)</rp></ruby>後</p>")
        #expect(result.doc.lastSourceText == "漢注後")
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first {
            $0.renderedTextOverride == "かん"
        })
        #expect(reading.sourceRange.length == 0)
        #expect(reading.font.pointSize == 10)
        let base = try #require(BrowserLayoutTestSupport.fragment("漢", in: result))
        let after = try #require(BrowserLayoutTestSupport.fragment("後", in: result))
        #expect(reading.rect.rawValue.minX >= base.rect.rawValue.minX)
        #expect(reading.rect.rawValue.maxX <= after.rect.rawValue.minX + 0.5)
    }

    /// Text a `display: table` box or a row holds gets the anonymous cell CSS 2.1 §17.2.1
    /// puts around it: laid out inside the table, before the row it precedes.
    @Test func textATableHoldsGetsACell() async throws {
        let css = ".t { display: table } .r { display: table-row } .c { display: table-cell }"
        let table = try await Self.layout("<div class='t'>散文<div class='r'><div class='c'>格</div></div></div>", css: css)
        #expect(table.doc.lastSourceText.contains("散文"))
        let stray = try #require(BrowserLayoutTestSupport.fragment("散文", in: table))
        let cell = try #require(BrowserLayoutTestSupport.fragment("格", in: table))
        #expect(stray.rect.rawValue.maxY <= cell.rect.rawValue.minY + 0.5)
        let row = try await Self.layout("<div class='t'><div class='r'>列字<div class='c'>格</div></div></div>", css: css)
        let text = try #require(BrowserLayoutTestSupport.fragment("列字", in: row))
        let beside = try #require(BrowserLayoutTestSupport.fragment("格", in: row))
        #expect(text.rect.rawValue.maxX <= beside.rect.rawValue.minX + 0.5)
        #expect(abs(text.rect.rawValue.minY - beside.rect.rawValue.minY) < 0.5)
    }

    /// An inside marker opens its item's first line as generated text: the counter and its
    /// suffix, or a bullet character and a space, holding no source text.
    @Test func anInsideMarkerOpensTheFirstLine() async throws {
        let result = try await Self.layout("<ol style='list-style-position:inside'><li>甲</li><li>乙</li></ol>"
            + "<ul style='list-style-position:inside'><li>丙</li></ul>")
        #expect(result.doc.lastSourceText == "甲乙丙")
        let fragments = BrowserLayoutTestSupport.allTextFragments(result.pages)
        for (marker, item) in [("1. ", "甲"), ("2. ", "乙"), ("\u{2022} ", "丙")] {
            let drawn = try #require(fragments.first { $0.renderedTextOverride == marker }, "\(marker)")
            let text = try #require(BrowserLayoutTestSupport.fragment(item, in: result))
            #expect(drawn.sourceRange.length == 0)
            #expect(abs(drawn.rect.rawValue.minY - text.rect.rawValue.minY) < 0.5, "\(marker)")
            #expect(drawn.rect.rawValue.maxX <= text.rect.rawValue.minX + 0.5, "\(marker)")
        }
    }

    /// A picture given a table role is no table part: it keeps its picture and its place in
    /// the source, outside a table or in one, whether it loads or not.
    @Test(arguments: [true, false])
    func aPictureWithATableRoleKeepsItsPlace(loads: Bool) async throws {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 500, rootFontSize: 20,
                                         fontFamilies: ["PingFangTC-Regular"], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 20), color: .gray)
        for (body, source) in [
            ("<p>A<img src='a.png' style='display:table-row'/>B</p>", "A\u{FFFC}B"),
            ("<div style='display:table'><div style='display:table-row'><div style='display:table-cell'>C</div></div>"
                + "<img src='a.png' style='display:table-row'/></div><p>D</p>", "C\u{FFFC}D"),
            ("<div><img src='a.png' style='display:table-cell'/>E</div>", "\u{FFFC}E"),
        ] {
            let document = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>", cssTexts: [],
                                                 config: config, imageLoader: { _ in loads ? image : nil })
            _ = try await document.renderPages(containerSize: CGSize(width: 300, height: 500))
            #expect(document.lastSourceText == source, "\(body)")
        }
    }

    /// A reading of a ruby the layout sets as inline content holds no source text whatever its
    /// `display`: a block or inline-block `rt` is not built as a box of its own.
    @Test(arguments: ["block", "inline-block"])
    func aReadingOfAnyDisplayHoldsNoSource(display: String) async throws {
        let result = try await Self.layout("<p><ruby>漢<rt style='display:\(display)'>かん</rt><rp style='display:\(display)'>)</rp></ruby>後</p>")
        #expect(result.doc.lastSourceText == "漢後")
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first {
            $0.renderedTextOverride == "かん"
        })
        #expect(reading.sourceRange.length == 0)
    }

    /// An inside marker on a page of its own: the page starts where the marker stands, and the
    /// item's first character finds the page it is on.
    @Test func aPageOfAMarkerAloneStartsWhereItStands() async throws {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 30, rootFontSize: 20,
                                         fontFamilies: ["PingFangTC-Regular"], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        let document = BrowserLayoutDocument(
            html: "<html><body><p>A</p><ul style='list-style-position:inside'><li><p>B</p></li></ul></body></html>",
            cssTexts: ["body, p, ul { margin: 0; padding: 0 } p, li { line-height: 24px }"], config: config)
        let pages = try await document.renderPages(containerSize: CGSize(width: 300, height: 30))
        let source = document.lastSourceText
        #expect(source == "AB")
        #expect(pages.count == 3)
        let ranges = BrowserPageGeometry.buildPageRanges(pages, sourceText: source)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.location <= $1.location }, "\(ranges)")
        #expect(ranges.dropLast().allSatisfy { $0.location < (source as NSString).length }, "\(ranges)")
        let page = BrowserPageGeometry.pageIndex(forCharOffset: 1, ranges: ranges, sourceText: source)
        let holding = pages.firstIndex { page in
            BrowserLayoutTestSupport.allTextFragments([page]).contains { $0.sourceRange.location == 1 && $0.sourceRange.length == 1 }
        }
        #expect(page == holding)
    }

    /// The source is the same whatever a marker's position: white space that would lead an
    /// item's text is dropped after an inside marker as before an outside one.
    @Test func aMarkersPositionMovesNoSource() async throws {
        let body = "<ul style='list-style-position:%@'><li>\n  <span>甲</span> 乙</li></ul>"
        let inside = try await Self.layout(body.replacingOccurrences(of: "%@", with: "inside"))
        let outside = try await Self.layout(body.replacingOccurrences(of: "%@", with: "outside"))
        #expect(inside.doc.lastSourceText == outside.doc.lastSourceText)
        #expect(inside.doc.lastSourceText == "甲 乙")
    }

    /// A no-break or ideographic space between rows outside a table is content, not the white
    /// space an anonymous table passes by: it stays in the source.
    @Test func aSpaceThatDoesNotCollapseStaysBetweenRows() async throws {
        let row = "<div style='display:table-row'><div style='display:table-cell'>%@</div></div>"
        for space in ["\u{00A0}", "\u{3000}"] {
            let result = try await Self.layout("<div>" + row.replacingOccurrences(of: "%@", with: "甲") + space
                + row.replacingOccurrences(of: "%@", with: "乙") + "</div>")
            #expect(result.doc.lastSourceText.contains(space), "\(space.unicodeScalars.first!.value)")
            #expect(result.doc.lastSourceText.contains("甲") && result.doc.lastSourceText.contains("乙"))
        }
    }

    /// A table in an `object`'s fallback content is flow like any other: past the nesting limit,
    /// it is laid out as blocks, so it stands within the stack (`NestingStackTests`).
    @Test func aTableInAnObjectsFallbackIsLaidOutAsBlocksPastTheLimit() throws {
        let tables = String(repeating: "<div style='display:table'>", count: 5) + "<p>x</p>"
            + String(repeating: "</div>", count: 5)
        var metrics = LayoutMetrics()
        let result = try CurrentCSSFrontend().buildStyleTree(
            html: "<html><body><object data='missing.svg' style='display:block'>\(tables)</object></body></html>",
            cssTexts: [], config: BrowserLayoutConfig(), metrics: &metrics)
        func depth(_ node: ComputedStyleNode) -> Int {
            let own = node.style.display == .table ? 1 : 0
            return own + node.children.reduce(0) { deepest, child in
                guard case .element(let element) = child else { return deepest }
                return max(deepest, depth(element))
            }
        }
        #expect(depth(result.rootNode) == 5)
        #expect(depth(TableSupport.flatteningTablesPastLimits(result.rootNode)) == TableSupport.maximumTableNesting)
    }

    /// A picture given a table role is content in an inline-table as in any table: the
    /// inline-table around it and its text is one box on the line, and they keep their place.
    @Test(arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func aPictureWithARowRoleIsContentInAnInlineTable(mode: ReaderWritingMode) async throws {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 500, rootFontSize: 20,
                                         fontFamilies: ["PingFangTC-Regular"], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        config.writingMode = mode
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 20), color: .gray)
        let document = BrowserLayoutDocument(
            html: "<html><body><p><ruby><span style='display:inline-table'>甲<img src='a.png' style='display:table-row'/>乙</span>"
                + "<rt>讀音</rt></ruby>後</p></body></html>",
            cssTexts: [mode == .horizontal ? "" : Self.vertical], config: config, imageLoader: { _ in image })
        _ = try await document.renderPages(containerSize: CGSize(width: 300, height: 500))
        #expect(document.lastSourceText == "甲\u{FFFC}乙後")
    }

    /// A ruby's reading given a table role is still its reading: no anonymous table takes it,
    /// and it holds no source text.
    @Test(arguments: ["table-cell", "table-caption", "table-row"])
    func aReadingWithATableRoleHoldsNoSource(display: String) async throws {
        for mode in [ReaderWritingMode.horizontal, .verticalRTL] {
            let result = try await Self.layout("<p><ruby>漢<rt style='display:\(display)'>かん</rt></ruby>後</p>",
                                               css: mode == .horizontal ? "" : Self.vertical, mode: mode)
            #expect(result.doc.lastSourceText == "漢後", "\(mode)")
        }
    }

    /// A box pinned in one the engine lays out in the flow has no containing block it places it in:
    /// it goes in the flow too, and what follows starts below it.
    @Test func aBoxPinnedInOneLaidOutInTheFlowGoesInTheFlow() async throws {
        let result = try await Self.layout("<div><div style='position:absolute;top:0;left:0'>"
            + "<div style='position:absolute;top:0;left:0'>絶</div></div></div><p>後</p>")
        let box = try #require(BrowserLayoutTestSupport.fragment("絶", in: result))
        let after = try #require(BrowserLayoutTestSupport.fragment("後", in: result))
        #expect(after.rect.rawValue.minY >= box.rect.rawValue.maxY - 0.5)
    }

    /// A line feed `pre-line` keeps between two rows outside a table is content: it stays in
    /// the source between them.
    @Test func aLineFeedPreLineKeepsStaysBetweenRows() async throws {
        let row = "<div style='display:table-row'><div style='display:table-cell'>%@</div></div>"
        let result = try await Self.layout("<div style='white-space:pre-line'>" + row.replacingOccurrences(of: "%@", with: "甲")
            + "\n" + row.replacingOccurrences(of: "%@", with: "乙") + "</div>")
        let source = result.doc.lastSourceText
        let first = try #require(source.firstIndex(of: "甲"))
        let second = try #require(source.firstIndex(of: "乙"))
        #expect(source[first..<second].contains("\n"), "\(source.debugDescription)")
    }

    /// A positioned box the engine does not place is laid out where it stands in the flow.
    @Test func anAbsoluteBoxItDoesNotPlaceStaysInTheFlow() async throws {
        let result = try await Self.layout("<p>前</p><div><div style='position:absolute;top:0;left:0'>絶</div></div><p>後</p>")
        let before = try #require(BrowserLayoutTestSupport.fragment("前", in: result))
        let box = try #require(BrowserLayoutTestSupport.fragment("絶", in: result))
        let after = try #require(BrowserLayoutTestSupport.fragment("後", in: result))
        #expect(box.rect.rawValue.minY >= before.rect.rawValue.maxY - 0.5)
        #expect(after.rect.rawValue.minY >= box.rect.rawValue.maxY - 0.5)
    }
}
