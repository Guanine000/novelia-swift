import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import YueduCoreText

/// A table's captions and column elements (CSS 2.1 §17.3, §17.4): where a
/// caption sits and how wide it is, what a column element's `width` and
/// `span` do, and where its background paints.
struct BrowserTableCaptionColumnTests {

    private let resetCSS = """
        body { margin: 0; padding: 0; line-height: 1; }
        table { border-spacing: 0; margin: 0; }
        td, th, caption { padding: 0; line-height: 1; }
        .w { width: 100px; }
        """

    private func layout(_ body: String, css: String = "", width: CGFloat = 400)
        async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument)
    {
        try await BrowserLayoutTestSupport.layout(
            "<html><body>\(body)</body></html>", cssTexts: [resetCSS + css], width: width, height: 800)
    }

    private func rect(_ text: String, in result: (pages: [PageFragments], doc: BrowserLayoutDocument)) throws -> CGRect {
        try #require(BrowserLayoutTestSupport.fragment(text, in: result), "\(text)").rect.rawValue
    }

    /// Every fill in paint order.
    private func fills(_ pages: [PageFragments]) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill): result.append(fill)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        for page in pages { walk(page.fragments) }
        return result
    }

    private func rgb(_ color: UIColor) -> [Int] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }

    // MARK: - Captions

    /// The caption is above the table and as wide as it, its text centered.
    @Test func aCaptionSitsAboveTheTableCenteredOnIt() async throws {
        let result = try await layout(
            "<table><caption>CAP</caption><tr><td class=\"w\">Q</td><td class=\"w\">Z</td></tr></table>")
        let caption = try rect("CAP", in: result)
        let cell = try rect("Q", in: result)
        #expect(abs(caption.minY) < 0.5)
        #expect(cell.minY >= caption.maxY - 0.5, "\(caption) \(cell)")
        #expect(abs(caption.midX - 100) < 1, "\(caption)")
    }

    @Test func captionSideBottomPutsItUnderTheTable() async throws {
        let result = try await layout(
            "<table><caption>CAP</caption><tr><td class=\"w\">Q</td><td class=\"w\">Z</td></tr></table>",
            css: "caption { caption-side: bottom; }")
        let caption = try rect("CAP", in: result)
        let cell = try rect("Q", in: result)
        #expect(abs(cell.minY) < 0.5, "\(caption) \(cell)")
        #expect(caption.minY >= cell.maxY - 0.5)
        #expect(abs(caption.midX - 100) < 1, "\(caption)")
    }

    /// The table's margins are around its captions too.
    @Test func theTablesMarginsAreAroundItsCaptions() async throws {
        let result = try await layout(
            "<table><caption>CAP</caption><tr><td class=\"w\">Q</td><td class=\"w\">Z</td></tr></table><p>N</p>",
            css: "table { margin: 10px 0 20px 40px; } p { margin: 0; }")
        let caption = try rect("CAP", in: result)
        let cell = try rect("Q", in: result)
        let next = try rect("N", in: result)
        #expect(abs(cell.minX - 40) < 0.5, "\(caption) \(cell) \(next)")
        #expect(abs(caption.minY - 10) < 0.5)
        #expect(abs(caption.midX - 140) < 1, "\(caption)")
        #expect(abs(next.minY - (cell.maxY + 20)) < 0.5, "\(next) \(cell)")
    }

    /// A caption wraps at the table's width, not at the page's.
    @Test func aLongCaptionWrapsAtTheTablesWidth() async throws {
        let result = try await layout(
            "<table><caption>AAAA BBBB CCCC DDDD EEEE</caption><tr><td class=\"w\">X</td></tr></table>")
        let tableTop = try rect("X", in: result).minY
        let text = BrowserLayoutTestSupport.allTextFragments(result.pages)
            .filter { $0.rect.rawValue.minY < tableTop }
        let lines = Set(text.map { Int($0.rect.rawValue.minY.rounded()) })
        #expect(lines.count > 1, "\(text.map(\.rect))")
        #expect(text.allSatisfy { $0.rect.rawValue.maxX <= 100.5 }, "\(text.map(\.rect))")
    }

    /// A table is at least as wide as its caption's longest word, and its
    /// columns share the room by their content (WebKit: S025 chapter 2's two
    /// one-letter cells under a long caption).
    @Test func aTableIsAsWideAsItsCaptionsLongestWord() async throws {
        let result = try await layout(
            "<table><caption>MMMMMMMMMMMM Q</caption><tr><td>K</td><td>Z</td></tr></table>")
        let word = try rect("MMMMMMMMMMMM", in: result)
        // The table is the word's width: "Q" does not fit beside it.
        #expect(try rect("Q", in: result).minY > word.minY)
        // The two columns share the width in proportion to the letters they hold.
        let first = try rect("K", in: result), second = try rect("Z", in: result)
        let expected = word.width * first.width / (first.width + second.width)
        #expect(abs(second.minX - expected) < 0.5, "\(second) \(first) \(word)")
    }

    /// `caption-side` is inherited: set on the table, it puts the caption below.
    @Test func captionSideComesFromTheTable() async throws {
        let result = try await layout(
            """
            <table class="b"><caption>UNDER</caption><tr><td class="w">Q</td></tr></table>\
            <table class="b"><caption class="t">OVER</caption><tr><td class="w">Z</td></tr></table>
            """,
            css: "table.b { caption-side: bottom; } caption.t { caption-side: top; }")
        #expect(try rect("UNDER", in: result).minY > rect("Q", in: result).minY)
        #expect(try rect("OVER", in: result).minY < rect("Z", in: result).minY)
    }

    /// A table's `max-width` limits the box its captions are laid out in.
    @Test func aCaptionTakesTheTablesLimitedWidth() async throws {
        let result = try await layout(
            "<table class=\"m\"><caption>CAP</caption><tr><td>Q</td></tr></table>",
            css: "table.m { width: 100%; max-width: 200px; }")
        let caption = try rect("CAP", in: result)
        #expect(abs(caption.midX - 100) < 1, "\(caption)")
    }

    /// A column's width does not depend on which row comes first: a cell's
    /// own width and another cell's content in the same column.
    @Test(arguments: [true, false])
    func aColumnIsTheSameWhicheverRowComesFirst(widthFirst: Bool) async throws {
        let sized = "<tr><td class=\"forty\">a</td><td>X</td></tr>"
        let long = "<tr><td>LONGLONGLONG</td><td>Y</td></tr>"
        let result = try await layout("<table>\(widthFirst ? sized + long : long + sized)</table>",
                                      css: "td.forty { width: 40px; }")
        let word = try rect("LONGLONGLONG", in: result)
        #expect(abs(try rect("X", in: result).minX - word.maxX) < 0.5)
    }

    /// Thousands of column elements spanning a thousand columns each, over a
    /// table of one cell: a style is kept per element, not per column.
    @Test func manyWideColumnElements() async throws {
        let columns = String(repeating: "<col span=\"1000\" class=\"bg\"/>", count: 2000)
        let result = try await layout("<table>\(columns)<tr><td class=\"w\">ONLY</td></tr></table>",
                                      css: "col.bg { background-color: #00ff00; }")
        #expect(fills(result.pages).contains { rgb($0.color) == [0, 255, 0] })
        #expect(try rect("ONLY", in: result).minX < 1)
    }

    /// A length on a column, or on a cell, never makes the column narrower
    /// than a word its cell cannot break.
    @Test(arguments: [true, false]) func aFixedColumnIsAtLeastItsCellsLongestWord(onColumn: Bool) async throws {
        let columns = onColumn ? "<col class=\"narrow\"/>" : ""
        let first = onColumn ? "<td>UNBREAKABLEWORD</td>" : "<td class=\"narrow\">UNBREAKABLEWORD</td>"
        let result = try await layout("<table>\(columns)<tr>\(first)<td class=\"w\">NEXT</td></tr></table>",
                                      css: ".narrow { width: 10px; }")
        let word = try rect("UNBREAKABLEWORD", in: result), next = try rect("NEXT", in: result)
        #expect(next.minX >= word.maxX - 0.5, "\(word) \(next)")
    }

    /// The table box keeps its own border and background; the captions are
    /// outside them.
    @Test func theTableBackgroundIsNotUnderItsCaption() async throws {
        let result = try await layout(
            "<table class=\"t\"><caption>CAP</caption><tr><td class=\"w\">Q</td></tr></table>",
            css: "table.t { background-color: #ff0000; }")
        let caption = try rect("CAP", in: result)
        let table = try #require(fills(result.pages).first { rgb($0.color) == [255, 0, 0] })
        #expect(table.rect.rawValue.minY >= caption.maxY - 0.5, "\(table.rect) \(caption)")
        #expect(abs(table.rect.rawValue.width - 100) < 0.5)
    }

    /// A caption below a table that runs over several pages is on its last
    /// page, and every page start still finds its page.
    @Test func aBottomCaptionAcrossPagesKeepsPageStarts() async throws {
        var rows = ""
        for index in 1...10 { rows += "<tr><td class=\"w\">R\(index)</td></tr>" }
        let (pages, doc) = try await BrowserLayoutTestSupport.layout(
            "<html><body><table><caption>CAP</caption>\(rows)</table></body></html>",
            cssTexts: [resetCSS + "caption { caption-side: bottom; }"], width: 400, height: 60)
        #expect(pages.count > 2)
        let source = doc.lastSourceText as NSString
        let captionPage = pages.firstIndex { page in
            BrowserLayoutTestSupport.allTextFragments([page]).contains {
                $0.sourceRange.length > 0 && source.substring(with: $0.sourceRange) == "CAP"
            }
        }
        #expect(captionPage == pages.count - 1)
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(pages, sourceText: doc.lastSourceText)
    }

    // MARK: - Columns

    @Test func aColumnWidthSizesItsColumn() async throws {
        let result = try await layout(
            "<table><col class=\"c\"/><tr><td>A</td><td>B</td></tr></table>",
            css: "col.c { width: 120px; }")
        #expect(abs(try rect("B", in: result).minX - 120) < 0.5)
    }

    /// A group's width sizes the columns it holds when they give none.
    @Test func aColumnGroupWidthSizesItsColumns() async throws {
        let result = try await layout(
            "<table><colgroup class=\"g\"><col/><col/></colgroup><tr><td>A</td><td>B</td><td>C</td></tr></table>",
            css: "colgroup.g { width: 60px; }")
        #expect(abs(try rect("B", in: result).minX - 60) < 0.5)
        #expect(abs(try rect("C", in: result).minX - 120) < 0.5)
    }

    /// `span` makes one column element several columns; a group holding no
    /// column elements is as many as its own `span`.
    @Test func spanCountsColumns() async throws {
        let css = ".a { width: 50px; } .b { width: 80px; }"
        let col = try await layout(
            "<table><col span=\"2\" class=\"a\"/><col class=\"b\"/><tr><td>A</td><td>B</td><td>C</td><td>D</td></tr></table>",
            css: css)
        #expect(abs(try rect("B", in: col).minX - 50) < 0.5)
        #expect(abs(try rect("C", in: col).minX - 100) < 0.5)
        #expect(abs(try rect("D", in: col).minX - 180) < 0.5)
        let group = try await layout(
            "<table><colgroup span=\"2\" class=\"a\"></colgroup><col class=\"b\"/><tr><td>A</td><td>B</td><td>C</td><td>D</td></tr></table>",
            css: css)
        #expect(abs(try rect("C", in: group).minX - 100) < 0.5)
        #expect(abs(try rect("D", in: group).minX - 180) < 0.5)
    }

    /// A cell's own width sizes its column over the column element's.
    @Test func aCellWidthWinsOverItsColumns() async throws {
        let result = try await layout(
            "<table><col class=\"c\"/><tr><td class=\"w\">A</td><td>B</td></tr></table>",
            css: "col.c { width: 40px; }")
        #expect(abs(try rect("B", in: result).minX - 100) < 0.5)
    }

    /// In a table wider than its columns, a column a width sized keeps it and
    /// the columns sized by their content take the rest, in proportion to
    /// their content (WebKit `AutoTableLayout::layout`).
    @Test func roomLeftOverGoesToContentSizedColumns() async throws {
        let result = try await layout(
            "<table class=\"t\"><col class=\"c\"/><tr><td>A</td><td>B</td><td>C</td></tr></table>",
            css: "table.t { width: 300px; } col.c { width: 100px; }")
        let b = try rect("B", in: result), c = try rect("C", in: result)
        #expect(abs(b.minX - 100) < 0.5)
        let ratio = (c.minX - b.minX) / (300 - c.minX)
        #expect(abs(ratio - b.width / c.width) < 0.01, "\(b) \(c)")
    }

    /// A percentage is of the table's width.
    @Test func aPercentageColumnIsOfTheTablesWidth() async throws {
        let result = try await layout(
            "<table class=\"t\"><col class=\"c\"/><tr><td>A</td><td>B</td></tr></table>",
            css: "table.t { width: 400px; } col.c { width: 25%; }")
        #expect(abs(try rect("B", in: result).minX - 100) < 0.5)
    }

    /// In a table as wide as its columns, a percentage column holding its
    /// content is that share of the table (WebKit `AutoTableLayout`).
    @Test(arguments: ["col.p { width: 50%; }", "td.p { width: 50%; }"])
    func aPercentageColumnInAnAutoWidthTable(css: String) async throws {
        let result = try await layout(
            "<table class=\"t\"><col class=\"p\"/><tr><td class=\"p\">MMMM</td><td>B</td></tr></table>",
            css: css + " table.t { background-color: #ff0000; }")
        let wide = try rect("MMMM", in: result), b = try rect("B", in: result)
        let table = try #require(fills(result.pages).first { rgb($0.color) == [255, 0, 0] })
        #expect(abs(b.minX - wide.width) < 0.5, "\(wide) \(b)")
        #expect(abs(table.rect.rawValue.width - 2 * wide.width) < 0.5, "\(table.rect)")
    }

    /// Under each cell, its first column's group and then the column paint
    /// their backgrounds, each over the whole cell; the cell's own paints
    /// over them.
    @Test func columnBackgroundsPaintUnderTheirCells() async throws {
        let result = try await layout(
            """
            <table><colgroup class="g"><col class="c"/><col/></colgroup>\
            <tr><td class="w">A</td><td class="w own">B</td></tr></table>
            """,
            css: ".g { background-color: #00ff00; } .c { background-color: #ff0000; } .own { background-color: #0000ff; }")
        let all = fills(result.pages)
        func colors(at x: CGFloat) -> [[Int]] {
            all.filter { abs($0.rect.rawValue.minX - x) < 0.5 && abs($0.rect.rawValue.width - 100) < 0.5 }
                .map { rgb($0.color) }
        }
        #expect(colors(at: 0) == [[0, 255, 0], [255, 0, 0]])
        #expect(colors(at: 100) == [[0, 255, 0], [0, 0, 255]])
    }

    /// Column elements hold no text: what is in them is not drawn.
    @Test func columnElementsDrawNothing() async throws {
        let result = try await layout(
            "<table><colgroup><col/></colgroup><tr><td>A</td></tr></table>")
        let visible = BrowserLayoutTestSupport.visibleText(result.pages, sourceText: result.doc.lastSourceText)
        #expect(visible.trimmingCharacters(in: .whitespacesAndNewlines) == "A")
    }
}
