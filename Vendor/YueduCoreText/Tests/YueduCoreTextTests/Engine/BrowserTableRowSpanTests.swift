import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import YueduCoreText

/// Cells spanning rows (`rowspan`): where cells go in the grid, how tall the
/// rows get, what paints under a spanning cell, collapsed borders beside it,
/// and how paging keeps rows tied by a span together.
struct BrowserTableRowSpanTests {

    private let resetCSS = """
        body { margin: 0; padding: 0; line-height: 1; }
        p { margin: 0; }
        table { border-spacing: 0; margin: 0; }
        td, th { padding: 0; line-height: 1; }
        .w { width: 100px; }
        """

    private func layout(_ body: String, css: String = "", height: CGFloat = 800)
        async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument)
    {
        try await BrowserLayoutTestSupport.layout(
            "<html><body>\(body)</body></html>", cssTexts: [resetCSS + css], width: 400, height: height)
    }

    private func rect(_ text: String, in result: (pages: [PageFragments], doc: BrowserLayoutDocument)) throws -> CGRect {
        try #require(BrowserLayoutTestSupport.fragment(text, in: result), "\(text)").rect.rawValue
    }

    /// The page each text is on.
    private func pageOf(_ text: String, in result: (pages: [PageFragments], doc: BrowserLayoutDocument)) -> Int? {
        let source = result.doc.lastSourceText as NSString
        return result.pages.firstIndex { page in
            BrowserLayoutTestSupport.allTextFragments([page]).contains {
                $0.sourceRange.length > 0 && source.substring(with: $0.sourceRange) == text
            }
        }
    }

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

    // MARK: - The grid

    /// A cell takes the first column no cell above covers.
    @Test func cellsSkipColumnsCoveredFromAbove() async throws {
        let result = try await layout(
            "<table><tr><td rowspan=\"2\" class=\"w\">S</td><td class=\"w\">B</td></tr><tr><td>C</td></tr></table>")
        #expect(abs(try rect("C", in: result).minX - 100) < 0.5)
        #expect(abs(try rect("C", in: result).minY - 17) < 0.5)
    }

    /// WebKit takes `rowspan="0"` as 1 (`HTMLTableCellElement::rowSpan`).
    @Test func rowspanZeroSpansOneRow() async throws {
        let result = try await layout(
            "<table><tr><td rowspan=\"0\" class=\"w\">Z</td><td>R1</td></tr><tr><td>R2</td><td>X</td></tr></table>")
        #expect(abs(try rect("R2", in: result).minX) < 0.5)
    }

    /// A span ends with its row group: the next group's rows start below the
    /// rows it has.
    @Test func aSpanEndsWithItsRowGroup() async throws {
        let result = try await layout(
            """
            <table><tbody><tr><td rowspan="5" class="w">FIVE</td><td>R1</td></tr><tr><td>R2</td></tr></tbody>\
            <tbody><tr><td>NEXT</td><td>N1</td></tr></tbody></table>
            """)
        #expect(abs(try rect("NEXT", in: result).minY - 34) < 0.5)
        #expect(abs(try rect("NEXT", in: result).minX) < 0.5)
        // Middle of its two rows.
        #expect(abs(try rect("FIVE", in: result).minY - 8.5) < 0.5)
    }

    // MARK: - Row heights

    /// A spanning cell taller than its rows makes the last of them taller and
    /// leaves the others, as WebKit lays it out (S025 chapter 3: 31.5, 36 and
    /// 31.5 under a 126 cell became 31.5, 36 and 54.5).
    @Test func aTallSpanningCellGrowsItsLastRow() async throws {
        let result = try await layout(
            """
            <table><tr><td rowspan="3" class="w tall">S</td><td>R1</td></tr>\
            <tr><td class="mid">R2</td></tr><tr><td>R3</td></tr>\
            <tr><td>A</td><td>AFTER</td></tr></table>
            """,
            css: ".tall { height: 120px; vertical-align: top; } .mid { height: 30px; }")
        #expect(abs(try rect("S", in: result).minY) < 0.5)
        #expect(abs(try rect("R1", in: result).minY) < 0.5)
        let r2 = try rect("R2", in: result)
        #expect(abs(r2.minY - 23.5) < 0.5, "\(r2)")
        // The third row runs from 47 to 120; its cell is in the middle of it.
        #expect(abs(try rect("R3", in: result).minY - 75) < 0.5)
        #expect(abs(try rect("AFTER", in: result).minY - 120) < 0.5)
    }

    /// A row whose only cell spans the next row is as tall as nothing.
    @Test func aRowHoldingOnlyASpanningCellHasNoHeight() async throws {
        let result = try await layout(
            "<table><tr><td rowspan=\"2\" class=\"w\">ALONE</td></tr><tr><td>BELOW</td></tr></table><p>PZ</p>")
        #expect(abs(try rect("BELOW", in: result).minY) < 0.5)
        #expect(abs(try rect("ALONE", in: result).minY) < 0.5)
        #expect(abs(try rect("PZ", in: result).minY - 17) < 0.5)
    }

    /// `height` under `box-sizing: border-box` is the cell's border box.
    @Test func aBorderBoxCellHeightIncludesItsPadding() async throws {
        let result = try await layout(
            "<table><tr><td class=\"bb\">ONE</td></tr><tr><td>NEXT</td></tr></table>",
            css: "td.bb { box-sizing: border-box; height: 60px; padding: 10px; }")
        #expect(abs(try rect("NEXT", in: result).minY - 60) < 0.5)
    }

    // MARK: - Paint

    /// A spanning cell paints its first row's background over all of itself; a
    /// later row's paints only under that row's own cells (S025 chapter 6).
    @Test func aSpanningCellPaintsItsFirstRowsBackground() async throws {
        let result = try await layout(
            """
            <table><tr class="one"><td rowspan="2" class="w">S</td><td class="w">A</td></tr>\
            <tr class="two"><td class="w">B</td></tr></table>
            """,
            css: "tr.one { background-color: #0000ff; } tr.two { background-color: #ff0000; }")
        let all = fills(result.pages)
        let blue = all.filter { rgb($0.color) == [0, 0, 255] }
        let red = all.filter { rgb($0.color) == [255, 0, 0] }
        let spanning = try #require(blue.first { abs($0.rect.rawValue.minX) < 0.5 })
        #expect(abs(spanning.rect.rawValue.height - 34) < 0.5)
        #expect(red.count == 1)
        #expect(red.allSatisfy { abs($0.rect.rawValue.minX - 100) < 0.5 }, "\(red.map(\.rect))")
    }

    /// In a collapsed table a cell beside a spanning cell meets its border.
    @Test func collapsedBordersMeetASpanningCell() async throws {
        let result = try await layout(
            "<table class=\"c\"><tr><td rowspan=\"2\" class=\"w thick\">S</td><td class=\"w\">A</td></tr><tr><td class=\"w\">B</td></tr></table>",
            css: "table.c { border-collapse: collapse; } td { border: 1px solid black; } td.thick { border-right: 4px solid red; }")
        let cells = fills(result.pages).filter { $0.borderTop.isCentredOnEdge }
        let b = try rect("B", in: result)
        let below = try #require(cells.first { $0.rect.rawValue.contains(CGPoint(x: b.midX, y: b.midY)) })
        #expect(below.borderLeft.width == 4)
        #expect(below.borderLeft.color == UIColor.red)
        // The spanning cell reaches the table's last row and paints its bottom.
        let spanning = try #require(cells.first { $0.rect.rawValue.minX < 1 })
        #expect(spanning.borderBottom.isVisible)
    }

    // MARK: - Paging

    /// Rows tied by a span go to the next page together when they fit one.
    @Test func rowsTiedByASpanMoveTogether() async throws {
        let result = try await layout(
            """
            <p>P1</p><p>P2</p><table><tr><td rowspan="2" class="w top">S</td><td>R1</td></tr>\
            <tr><td>R2</td></tr></table>
            """,
            css: ".top { vertical-align: top; }", height: 51)
        // The first row alone fits under P2; the two rows do not.
        #expect(pageOf("P1", in: result) == 0)
        #expect(pageOf("S", in: result) == 1)
        #expect(pageOf("R1", in: result) == 1)
        #expect(pageOf("R2", in: result) == 1)
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(result.pages, sourceText: result.doc.lastSourceText)
    }

    /// Rows tied by a span taller than a page run over the pages side by side
    /// with the spanning cell: nothing lands above a page's top.
    @Test func rowsTiedByASpanTallerThanAPage() async throws {
        var rows = "<tr><td rowspan=\"8\" class=\"w\">S1<br/>S2<br/>S3<br/>S4<br/>S5<br/>S6</td><td>R1</td></tr>"
        for index in 2...8 { rows += "<tr><td>R\(index)</td></tr>" }
        let result = try await layout("<table>\(rows)</table><p>END</p>", height: 60)
        #expect(result.pages.count > 2)
        for page in result.pages {
            for text in BrowserLayoutTestSupport.allTextFragments([page]) {
                #expect(text.rect.rawValue.minY >= -0.5 && text.rect.rawValue.maxY <= 60.5, "\(text.rect)")
            }
        }
        for text in ["S1", "S6", "R1", "R8", "END"] { #expect(pageOf(text, in: result) != nil, "\(text)") }
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(result.pages, sourceText: result.doc.lastSourceText)
    }

    /// A spanning cell's text, written before the later rows' cells, can land
    /// on a page after theirs: each page still starts after the one before.
    @Test func pagesStartInOrderWhenASpanningCellsTextLandsLater() async throws {
        var rows = "<tr><td rowspan=\"6\" class=\"w low\">LOW</td><td>R1</td></tr>"
        for index in 2...6 { rows += "<tr><td>R\(index)</td></tr>" }
        let result = try await layout("<table>\(rows)</table><p>END</p>",
                                      css: ".low { vertical-align: bottom; }", height: 51)
        let low = try #require(pageOf("LOW", in: result)), first = try #require(pageOf("R1", in: result))
        #expect(low > first)
        let ranges = BrowserPageGeometry.buildPageRanges(result.pages, sourceText: result.doc.lastSourceText)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.location <= $1.location }, "\(ranges)")
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(result.pages, sourceText: result.doc.lastSourceText)
    }

    /// The page after a band's first holds nothing but the spanning cell's
    /// text, which comes before the page before's in the source: it starts
    /// where that page does, never before it.
    @Test func aPageOfOnlyEarlierTextStartsWhereThePageBeforeDoes() async throws {
        let result = try await layout(
            "<table><tr><td rowspan=\"2\" class=\"w low\">LOW</td><td class=\"h\">TOP</td></tr>"
                + "<tr><td class=\"h\"></td></tr></table>",
            css: ".low { vertical-align: bottom; } td.h { height: 40px; }", height: 51)
        let low = try #require(pageOf("LOW", in: result)), top = try #require(pageOf("TOP", in: result))
        #expect(low > top)
        let ranges = BrowserPageGeometry.buildPageRanges(result.pages, sourceText: result.doc.lastSourceText)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.location <= $1.location }, "\(ranges)")
        let source = result.doc.lastSourceText
        #expect(BrowserPageGeometry.pageIndex(forCharOffset: ranges[top].location, ranges: ranges, sourceText: source) == top)
    }

    /// colspan is at most 1000, so a cell beside one spanning down from the
    /// row above cannot push the grid past the integers.
    @Test func aColspanBeyondAThousandIsAThousand() async throws {
        let result = try await layout(
            "<table><tr><td rowspan=\"2\">A</td><td>B</td></tr>"
                + "<tr><td colspan=\"9223372036854775807\">HUGE</td></tr></table><p>END</p>")
        #expect(pageOf("HUGE", in: result) != nil)
        #expect(pageOf("END", in: result) != nil)
    }

    /// A table thousands of columns wide by `colspan` places its cells and
    /// resolves its collapsed borders by cell, not by every column of every row.
    @Test func aTableThousandsOfColumnsWide() async throws {
        let wide = String(repeating: "<td colspan=\"1000\">W</td>", count: 40)
        let rows = String(repeating: "<tr><td>N</td></tr>", count: 300)
        let result = try await layout("<table class=\"c\"><tr>\(wide)</tr>\(rows)<tr><td>LAST</td></tr></table>",
                                      css: "table.c { border-collapse: collapse; } td { border: 1px solid black; }")
        #expect(pageOf("LAST", in: result) != nil)
    }

    /// The same band in the middle of its row group, a row above it and a row
    /// below: the band's rows are the ones walked side by side, counted from
    /// where it starts in the group.
    @Test func aTallBandInTheMiddleOfItsRowGroup() async throws {
        var rows = "<tr><td class=\"w\">ABOVE</td><td>A2</td></tr>"
        // The spanning cell is taller than its rows: the last of them sits
        // beside its lower lines, on a page before its last one.
        let lines = (1...14).map { "S\($0)" }.joined(separator: "<br/>")
        rows += "<tr><td rowspan=\"8\" class=\"w\">\(lines)</td><td>R1</td></tr>"
        for index in 2...8 { rows += "<tr><td>R\(index)</td></tr>" }
        rows += "<tr><td class=\"w\">BELOW</td><td>B2</td></tr>"
        let result = try await layout("<table><tbody>\(rows)</tbody></table><p>END</p>", height: 60)
        for page in result.pages {
            for text in BrowserLayoutTestSupport.allTextFragments([page]) {
                #expect(text.rect.rawValue.minY >= -0.5 && text.rect.rawValue.maxY <= 60.5, "\(text.rect)")
            }
        }
        let r8 = try #require(pageOf("R8", in: result)), below = try #require(pageOf("BELOW", in: result))
        #expect(r8 < (pageOf("S14", in: result) ?? 0))
        let s14 = try #require(pageOf("S14", in: result))
        #expect(below >= s14)
        for text in ["ABOVE", "S1", "R1", "B2", "END"] { #expect(pageOf(text, in: result) != nil, "\(text)") }
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(result.pages, sourceText: result.doc.lastSourceText)
    }
}
