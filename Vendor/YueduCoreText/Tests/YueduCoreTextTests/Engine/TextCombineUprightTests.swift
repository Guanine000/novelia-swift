import CoreText
import Testing
import UIKit
@testable import YueduCoreText
import YueduCoreTextTypography

@Suite("Authored 縦中横") @MainActor
struct TextCombineUprightTests {
    private static let em: CGFloat = 24

    private func layout(_ body: String, css: String = "", vertical: Bool = true) async throws
        -> (list: DisplayList, source: String, supported: Bool) {
        var config = BrowserLayoutConfig()
        config.writingMode = vertical ? .verticalRTL : .horizontal
        config.renderWidth = 240; config.renderHeight = 320
        config.rootFontSize = Self.em
        config.cjkTypographyStyle = .traditional
        let document = HTMLLayoutDocument(html: "<p>\(body)</p>",
            css: ["p{margin:0;line-height:1.75} .tcy{text-combine-upright:all}" + css], configuration: config)
        let supported = document.capabilities().supported
        guard supported else { return (DisplayList(items: []), "", false) }
        let session = try document.makePageSession()
        try await session.finish()
        let first = try #require(session.completedPages.first)
        return (DisplayListBuilder.build(for: first, sourceText: session.sourceText), session.sourceText, true)
    }

    private func texts(_ list: DisplayList) -> [DisplayTextItem] {
        list.items.compactMap { if case .text(let t) = $0 { return t }; return nil }
    }

    @Test("Values parse as CSS Writing Modes defines them")
    func parsing() {
        #expect(TextCombineUpright.parse("all") == .all)
        #expect(TextCombineUpright.parse("none") == TextCombineUpright.none)
        #expect(TextCombineUpright.parse("digits") == .digits(2))
        #expect(TextCombineUpright.parse("digits 4") == .digits(4))
        #expect(!TextCombineUpright.parse("digits 5").isSupported)
        #expect(!TextCombineUpright.parse("all 2").isSupported)
        #expect(TextCombineUpright.parseLegacy("horizontal") == .all)
        let parts = TextCombineUpright.digits(2).segments(of: "第12回と2014年")
        #expect(parts.map(\.text) == ["第", "12", "回と2014年"])
        #expect(parts.map(\.combined) == [false, true, false])
    }

    @Test("「12」 sits in one upright cell, centred on the column, its text kept")
    func oneCell() async throws {
        let (list, source, supported) = try await layout("第<span class='tcy'>12</span>回")
        #expect(supported)
        #expect(source.contains("第12回"))
        let items = texts(list)
        let cell = try #require(items.first { $0.writingMode == .horizontal })
        #expect(cell.text == "12")
        #expect(cell.sourceRange == (source as NSString).range(of: "12"))
        let before = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasSuffix("第") })
        let after = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasPrefix("回") })
        // Across: centred on the column the ideographs stand in.
        #expect(abs(cell.rect.rawValue.midX - before.rect.rawValue.midX) < 0.5, "cell \(cell.rect.rawValue) column \(before.rect.rawValue)")
        #expect(cell.rect.rawValue.width <= Self.em + 0.01)
        // Along: one em, between its neighbours.
        #expect(abs(cell.rect.rawValue.height - Self.em) < 0.01)
        #expect(abs(cell.rect.rawValue.minY - before.rect.rawValue.maxY) < 0.5 && abs(after.rect.rawValue.minY - cell.rect.rawValue.maxY) < 0.5,
                "before \(before.rect.rawValue) cell \(cell.rect.rawValue) after \(after.rect.rawValue)")
        // Hits reach each digit.
        let one = (source as NSString).range(of: "12").location
        let quarter = cell.rect.rawValue.width / 4
        #expect(list.sourceRange(at: CGPoint(x: cell.rect.rawValue.minX + quarter, y: cell.rect.rawValue.midY),
                                 sourceText: source) == NSRange(location: one, length: 1))
        #expect(list.sourceRange(at: CGPoint(x: cell.rect.rawValue.maxX - quarter, y: cell.rect.rawValue.midY),
                                 sourceText: source) == NSRange(location: one + 1, length: 1))
    }

    @Test("A range in a cell is selected as its column's, and the cell says it stands in one")
    func cellSelectsAsItsColumn() async throws {
        let (list, source, _) = try await layout("第<span class='tcy'>12</span>回")
        let items = texts(list)
        let cell = try #require(items.first { $0.writingMode == .horizontal })
        let before = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasSuffix("第") })
        #expect(cell.isCombinedUpright)
        #expect(items.filter(\.isCombinedUpright).count == 1)
        let digits = (source as NSString).range(of: "12")
        // As wide as the column the ideographs stand in, as long as the cell: underlines and
        // highlights sit where they do on every other character of it.
        let column = CGRect(x: before.rect.rawValue.minX, y: cell.rect.rawValue.minY,
                            width: before.rect.rawValue.width, height: cell.rect.rawValue.height)
        for range in [digits, NSRange(location: digits.location + 1, length: 1)] {
            let rects = list.selectionRects(for: range)
            #expect(rects.count == 1)
            let rect = try #require(rects.first)
            #expect(abs(rect.minX - column.minX) < 0.5 && abs(rect.maxX - column.maxX) < 0.5, "\(rect) \(column)")
            #expect(abs(rect.minY - column.minY) < 0.5 && abs(rect.maxY - column.maxY) < 0.5, "\(rect) \(column)")
        }
        // The column's edge beside the cell finds the cell; a caret in it lies across the column.
        let hit = try #require(list.sourceRange(at: CGPoint(x: column.minX + 1, y: column.midY), sourceText: source))
        #expect(NSIntersectionRange(hit, digits).length == hit.length)
        let caret = try #require(BrowserTextGeometry.caret(at: digits.location, isEnd: false, in: list))
        #expect(abs(caret.x - column.maxX) < 0.5 && abs(caret.y - column.minY) < 0.5)
        let end = try #require(BrowserTextGeometry.caret(at: NSMaxRange(digits), isEnd: true, in: list))
        #expect(abs(end.x - column.minX) < 0.5)
    }

    @Test("A scroll tile the cell's column reaches holds the cell, and a list tells a cell from plain text")
    func cellColumnInTilesAndComparisons() async throws {
        let (list, source, _) = try await layout("第<span class='tcy'>12</span>回")
        let items = texts(list)
        let cell = try #require(items.first { $0.isCombinedUpright })
        let before = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasSuffix("第") })
        let digits = (source as NSString).range(of: "12")
        // A tile over the column's edge beside the cell, short of its glyphs.
        let gap = cell.rect.rawValue.minX - before.rect.rawValue.minX
        #expect(gap > 2)
        let edge = CGRect(x: before.rect.rawValue.minX, y: cell.rect.rawValue.minY, width: gap - 1,
                          height: cell.rect.rawValue.height)
        let tile = list.items(in: edge)
        #expect(texts(tile).contains { $0.isCombinedUpright })
        let rect = try #require(tile.selectionRects(for: digits).first)
        #expect(abs(rect.minX) < 0.5 && abs(rect.width - before.rect.rawValue.width) < 0.5, "\(rect)")
        // The same line and rect without the column selects differently: not the same contents.
        var plain = cell
        plain.combinedUpright = nil
        let replaced = DisplayList(items: list.items.map { item in
            if case .text(let text) = item, text.isCombinedUpright { return .text(plain) }
            return item
        })
        #expect(list.hasSameContents(as: list))
        #expect(!list.hasSameContents(as: replaced))
    }

    @Test("A value it does not know is ignored, and the one before it stands")
    func unknownValueIgnored() async throws {
        // WKWebView iOS 27.2: `all` then `digits 5` combines; `digits 5` alone does not.
        let (kept, _, keptSupported) = try await layout(
            "第<span class='tcy odd'>12</span>回", css: ".odd{text-combine-upright:digits 5}")
        #expect(keptSupported)
        #expect(texts(kept).contains { $0.writingMode == .horizontal && $0.text == "12" })
        let (sameRule, _, _) = try await layout("第<span class='odd'>12</span>回",
            css: ".odd{text-combine-upright:all;text-combine-upright:digits 5}")
        #expect(texts(sameRule).contains { $0.writingMode == .horizontal && $0.text == "12" })
        let (alone, _, aloneSupported) = try await layout(
            "第<span class='odd'>12</span>回", css: ".odd{text-combine-upright:digits 5;-moz-text-combine-upright:all}")
        #expect(aloneSupported)
        #expect(!texts(alone).contains { $0.writingMode == .horizontal })
    }

    @Test("A wider run is compressed into the cell")
    func compressed() async throws {
        let (list, _, _) = try await layout("第<span class='tcy'>2014</span>年")
        let cell = try #require(texts(list).first { $0.writingMode == .horizontal })
        #expect(cell.text == "2014")
        #expect(cell.rect.rawValue.width <= Self.em + 0.01 && cell.rect.rawValue.width > Self.em * 0.9)
    }

    @Test("`digits 2` combines two-digit runs only")
    func digits() async throws {
        let (list, _, supported) = try await layout("第12回と2014年", css: " p{text-combine-upright:digits 2}")
        #expect(supported)
        let cells = texts(list).filter { $0.writingMode == .horizontal }
        #expect(cells.map(\.text) == ["12"])
    }

    @Test("A 縦中横 cell in a ruby's base is one cell of the base's line, its reading beside it")
    func cellInARubyBase() async throws {
        let (list, source, supported) = try await layout("平成<ruby><span class='tcy'>12</span><rt>じゅうに</rt></ruby>年")
        #expect(supported)
        #expect(source.contains("平成12年"))
        let items = texts(list)
        let cell = try #require(items.first { $0.writingMode == .horizontal && $0.text == "12" })
        #expect(cell.sourceRange == (source as NSString).range(of: "12"))
        let before = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasSuffix("成") })
        let after = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.hasPrefix("年") })
        // Across: centred on the column's centre line, which a vertical fragment's
        // baseline is; the reading widens the line box on one side only.
        #expect(abs(cell.rect.rawValue.midX - before.baselineY) < 0.5, "cell \(cell.rect.rawValue) centre \(before.baselineY)")
        #expect(abs(cell.rect.rawValue.height - Self.em) < 0.01)
        // The reading runs longer than the cell, so the base is spread under it: the cell
        // keeps its em, between its neighbours, in the order of the source.
        #expect(cell.rect.rawValue.minY >= before.rect.rawValue.maxY - 0.5)
        #expect(after.rect.rawValue.minY >= cell.rect.rawValue.maxY - 0.5)
        let reading = try #require(items.first { $0.text == "じゅうに" })
        // Over a vertical line is its right.
        #expect(reading.rect.rawValue.minX >= cell.rect.rawValue.maxX - 0.5)
    }

    @Test("A 縦中横 cell in a reading is one cell of the reading's line, an em of its font, beside the base")
    func cellInAReading() async throws {
        let (list, source, supported) = try await layout("第<ruby>十二<rt><span class='tcy'>12</span></rt></ruby>巻")
        #expect(supported)
        // A reading holds no characters of the source.
        #expect(source.contains("第十二巻"))
        #expect(!source.contains("12"))
        let items = texts(list)
        let cell = try #require(items.first { $0.writingMode == .horizontal && $0.text == "12" })
        let base = try #require(items.first { $0.writingMode == .verticalRTL && $0.text.contains("十二") })
        // The reading's em, half the base's (the UA sheet's rt font-size: 50%).
        #expect(abs(cell.rect.rawValue.height - Self.em / 2) < 0.01, "\(cell.rect.rawValue)")
        // Over a vertical line is its right, the cell centred along the base.
        #expect(cell.rect.rawValue.minX >= base.rect.rawValue.maxX - 0.5)
        #expect(abs(cell.rect.rawValue.midY - base.rect.rawValue.midY) < 1)
        #expect(cell.sourceRange == (source as NSString).range(of: "十二"))
    }

    @Test("A 縦中横 cell in a ruby's base takes one emphasis mark, as any cell does")
    func cellInABaseTakesOneMark() async throws {
        let (list, _, supported) = try await layout(
            "<span class='dot'>第<ruby><span class='tcy'>12</span><rt>じゅうに</rt></ruby>巻</span>",
            // On the left, the side the reading leaves free (a base takes marks only there).
            css: ".dot{-webkit-text-emphasis:filled dot;text-emphasis:filled dot;"
                + "-webkit-text-emphasis-position:over left;text-emphasis-position:over left}")
        #expect(supported)
        let cell = try #require(texts(list).first { $0.writingMode == .horizontal && $0.text == "12" })
        #expect(cell.textEmphasis?.cell == true, "\(String(describing: cell.textEmphasis))")
    }

    @Test("A ruby element that combines, handing the value to base and reading, is not laid out here; horizontal text ignores the property")
    func outsideScope() async throws {
        let (_, _, rubySupported) = try await layout("<ruby class='tcy'>12<rt>じゅうに</rt></ruby>")
        #expect(!rubySupported)
        let (list, _, supported) = try await layout("第<span class='tcy'>12</span>回", vertical: false)
        #expect(supported)
        #expect(texts(list).allSatisfy { $0.writingMode == .horizontal })
        #expect(texts(list).map(\.text).joined().contains("第12回"))
    }
}
