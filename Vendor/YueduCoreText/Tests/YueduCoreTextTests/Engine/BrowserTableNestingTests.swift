import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import YueduCoreText

/// A table inside a cell, and an auto or percentage table's width decided
/// against the containing block it is laid out in.
struct BrowserTableNestingTests {

    private let resetCSS = """
        body { margin: 0; padding: 0; line-height: 1; }
        p { margin: 0; }
        table { border-spacing: 0; margin: 0; }
        td, th { padding: 0; line-height: 1; }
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

    /// The inner table's cells sit side by side in the outer cell, and the
    /// outer column is as wide as the inner table's columns together.
    @Test func aTableInACellIsLaidOutInIt() async throws {
        let result = try await layout(
            "<table><tr><td>LEFT</td><td><table><tr><td>XONE</td><td>XTWO</td></tr>"
                + "<tr><td>YONE</td><td>YTWO</td></tr></table></td><td>RIGHT</td></tr></table>")
        let left = try rect("LEFT", in: result), right = try rect("RIGHT", in: result)
        let x1 = try rect("XONE", in: result), x2 = try rect("XTWO", in: result), y1 = try rect("YONE", in: result)
        #expect(abs(x1.minY - x2.minY) < 0.5 && x2.minX >= x1.maxX - 0.5, "\(x1) \(x2)")
        #expect(y1.minY >= x1.maxY - 0.5 && abs(y1.minX - x1.minX) < 0.5, "\(x1) \(y1)")
        #expect(x1.minX >= left.maxX - 0.5, "\(left) \(x1)")
        #expect(right.minX >= x2.maxX - 0.5, "\(x2) \(right)")
    }

    /// In a column narrower than it would like, the inner table takes what
    /// the cell leaves beside its own margins and border, and wraps its cells
    /// there. The words are short: two of them side by side fit, so the inner
    /// table's narrowest is less than the cell gives it.
    @Test func aTableInANarrowCellFitsIt() async throws {
        let words = String(repeating: "ab ", count: 30)
        let result = try await layout(
            "<table style=\"width: 200px\"><tr><td style=\"width: 100px\">LEFT</td><td>"
                + "<table class=\"inner\"><tr><td>\(words)</td><td>\(words)</td></tr></table></td></tr></table>",
            css: "table.inner { border: 5px solid black; margin: 0 10px; }")
        for text in BrowserLayoutTestSupport.allTextFragments(result.pages) where text.rect.rawValue.minX > 100 {
            #expect(text.rect.rawValue.minX >= 114.5 && text.rect.rawValue.maxX <= 185.5, "\(text.rect)")
        }
    }

    /// An inline-table with rows of its own is a table on the line: its
    /// first row sits on the line's baseline, the rows below hang under it,
    /// and the text after it follows on its right.
    @Test func anInlineTableWithRowsSitsOnTheLineByItsFirstRow() async throws {
        let css = """
            .it { display: inline-table; border: 1px solid #060; vertical-align: baseline; }
            .it .r { display: table-row; }
            .it .c { display: table-cell; padding: 0 3px; border: 1px solid #060; }
            """
        let result = try await layout(
            "<p>BEFORE <span class=\"it\"><span class=\"r\"><span class=\"c\">TA</span><span class=\"c\">TB</span></span>"
                + "<span class=\"r\"><span class=\"c\">LA</span><span class=\"c\">LB</span></span></span> AFTER</p>",
            css: css)
        func baseline(_ text: String) throws -> CGFloat {
            try #require(BrowserLayoutTestSupport.fragment(text, in: result), "\(text)").baselineY
        }
        let before = try rect("BEFORE", in: result), after = try rect("AFTER", in: result)
        let ta = try rect("TA", in: result), tb = try rect("TB", in: result), la = try rect("LA", in: result)
        #expect(abs(ta.minY - tb.minY) < 0.5 && tb.minX > ta.maxX, "\(ta) \(tb)")
        #expect(la.minY >= ta.maxY - 0.5 && abs(la.minX - ta.minX) < 0.5, "\(ta) \(la)")
        let line = try baseline("BEFORE"), first = try baseline("TA"), second = try baseline("LA")
        let following = try baseline("AFTER")
        #expect(abs(first - line) < 0.5, "first row on the baseline: \(line) \(first)")
        #expect(second > line + 10, "the second row hangs below it: \(second)")
        #expect(abs(following - line) < 0.5 && after.minX > tb.maxX, "\(tb) \(after)")
        #expect(ta.minX > before.maxX, "\(before) \(ta)")
    }

    /// An auto-width table in a block with side padding is at most what the
    /// padding leaves, not the width of the page.
    @Test func anAutoTableFitsThePaddingOfItsBlock() async throws {
        let words = (1...40).map { "word\($0)" }.joined(separator: " ")
        let result = try await layout(
            "<div style=\"padding: 0 50px\"><table><tr><td>\(words)</td></tr></table></div>")
        for text in BrowserLayoutTestSupport.allTextFragments(result.pages) {
            #expect(text.rect.rawValue.minX >= 49.5 && text.rect.rawValue.maxX <= 350.5, "\(text.rect)")
        }
    }

    /// A percentage table with a caption is a share of what its block's
    /// padding leaves, and its caption is as wide.
    @Test func aCaptionedPercentTableIsAShareOfItsPaddedBlock() async throws {
        let result = try await layout(
            "<div style=\"padding: 0 50px\"><table style=\"width: 50%\"><caption>CAP</caption>"
                + "<tr><td style=\"text-align: right\">CELL</td></tr></table></div>")
        let caption = try rect("CAP", in: result), cell = try rect("CELL", in: result)
        #expect(abs(cell.maxX - 200) < 0.5, "\(cell)")
        #expect(abs(caption.midX - 125) < 0.5, "\(caption)")
    }
}
