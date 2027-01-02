import Foundation
import Testing

@testable import YueduCoreText

/// Table admission (TableSupport): the supported subset renders through the
/// engine; anything outside it keeps the chapter on the webview path.
struct BrowserTableAdmissionTests {

    private func scan(_ html: String, css: [String] = [], writingMode: ReaderWritingMode = .horizontal)
        -> BrowserLayoutCapabilityResult
    {
        BrowserLayoutCapabilityScanner.scan(html: html, cssTexts: css, writingMode: writingMode)
    }

    private let simpleTable = """
        <html><body><table>
        <thead><tr><th>H1</th><th>H2</th></tr></thead>
        <tbody><tr><td>A</td><td>B</td></tr></tbody>
        <tfoot><tr><td colspan="2">F</td></tr></tfoot>
        </table></body></html>
        """

    @Test func basicTableIsSupported() {
        let result = scan(simpleTable)
        #expect(result.supported)
        #expect(result.unsupportedFeatures.isEmpty)
    }

    @Test func bareRowsAreSupported() {
        let result = scan("<html><body><table><tr><td>A</td></tr></table></body></html>")
        #expect(result.supported)
    }

    @Test func displayTableOnDivIsSupported() {
        let result = scan(
            "<html><body><div class=\"t\"><div class=\"r\"><div class=\"c\">A</div></div></div></body></html>",
            css: [".t { display: table } .r { display: table-row } .c { display: table-cell }"]
        )
        #expect(result.supported)
    }

    @Test func cellTextIndentIsSupported() {
        let result = scan(
            "<html><body><table><tr><td class=\"i\">A</td></tr></table></body></html>",
            css: [".i { text-indent: 1em; text-align: left; }"]
        )
        #expect(result.supported)
    }

    @Test func rowspanIsAdmitted() {
        let result = scan("<html><body><table><tr><td rowspan=\"2\">A</td></tr><tr><td>B</td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// A table's cells covering more rows together than the layout is sized
    /// for, each spanning thousands of empty rows, keeps the chapter off the
    /// engine; a long table of ordinary rows does not.
    @Test func aGridBeyondTheBudgetIsRejected() {
        let cells = String(repeating: "<td rowspan=\"5000\">S</td>", count: 300)
        let empty = String(repeating: "<tr></tr>", count: 4999)
        let huge = scan("<html><body><table><tr>\(cells)</tr>\(empty)</table></body></html>")
        #expect(!huge.supported)
        #expect(huge.unsupportedFeatures.contains(.table))
        let rows = String(repeating: "<tr><td>A</td><td>B</td><td>C</td></tr>", count: 2000)
        let long = scan("<html><body><table>\(rows)</table></body></html>")
        #expect(long.supported, "\(long.unsupportedFeatures)")
    }

    /// HTML §4.9.11: a colspan that does not parse to one or more is 1.
    @Test func colspanZeroIsOne() {
        let result = scan("<html><body><table><tr><td colspan=\"0\">A</td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// A table in a cell is a table of its own (`BrowserTableNestingTests`);
    /// so is a cell standing alone in a cell, in the table CSS puts around it.
    @Test func aTableInACellIsAdmitted() {
        let nested = scan(
            "<html><body><table><tr><td><table><tr><td>N</td></tr></table></td></tr></table></body></html>")
        #expect(nested.supported, "\(nested.unsupportedFeatures)")
        let stray = scan("<html><body><table><tr><td><div style=\"display: table-cell\">N</div></td></tr></table></body></html>")
        #expect(stray.supported, "\(stray.unsupportedFeatures)")
    }

    /// Each table in a cell stands on the stack of the one around it
    /// (`TableSupport.maximumTableNesting`): a third is past the budget, an
    /// inline-table with rows of its own counting as one.
    @Test func aThirdTableInsideIsRejected() {
        let cell = "<table><tr><td>", close = "</td></tr></table>"
        let two = scan("<html><body>" + String(repeating: cell, count: 2) + "N" + String(repeating: close, count: 2) + "</body></html>")
        #expect(two.supported, "\(two.unsupportedFeatures)")
        let three = scan("<html><body>" + String(repeating: cell, count: 3) + "N" + String(repeating: close, count: 3) + "</body></html>")
        #expect(!three.supported)
        #expect(three.unsupportedFeatures.contains(.table))
        let inlineTable = "<span style=\"display: inline-table\"><span style=\"display: table-row\">"
            + "<span style=\"display: table-cell\">N</span></span></span>"
        let inlineInTwo = scan("<html><body>" + String(repeating: cell, count: 2) + inlineTable
            + String(repeating: close, count: 2) + "</body></html>")
        #expect(!inlineInTwo.supported)
    }

    /// Layout keeps to the nesting limit when the host skips the capability check: a third
    /// table in a cell, which would overflow a 512 KB stack, is laid out as blocks, every
    /// character kept, in either writing mode. Admission still reports it.
    @MainActor
    @Test func aThirdTableInsideIsLaidOutAsBlocks() throws {
        let cell = "<table><tr><td>", close = "</td></tr></table>"
        for mode: ReaderWritingMode in [.horizontal, .verticalRTL] {
            var config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 10)
            config.writingMode = mode
            func html(_ depth: Int) -> String {
                "<html><body>" + String(repeating: cell, count: depth) + "N" + String(repeating: close, count: depth) + "</body></html>"
            }
            _ = try HTMLLayoutDocument(html: html(2), configuration: config).prepareContinuous(validateCapabilities: false)
            let deep = HTMLLayoutDocument(html: html(3), configuration: config)
            #expect(deep.capabilities().unsupportedFeatures == [.table], "\(mode)")
            let layout = try deep.prepareContinuous(validateCapabilities: false)
            #expect(layout.makeDocument().sourceText == "N", "\(mode)")
        }
    }

    /// The root is built as a block whatever its display: as a table it would lay out
    /// none of its rows, so the chapter is turned away, in either writing mode.
    @Test func aBodyLaidOutAsATableIsRejected() {
        for mode: ReaderWritingMode in [.horizontal, .verticalRTL] {
            let result = scan("<html><body style=\"display: table\"><div style=\"display: table-row\">"
                + "<div style=\"display: table-cell\">N</div></div></body></html>", writingMode: mode)
            #expect(!result.supported, "\(mode)")
            #expect(result.unsupportedFeatures.contains(.table), "\(mode)")
        }
    }

    /// A picture given a table role would lose its image and the U+FFFC it holds.
    @Test func aPictureInATableRoleIsRejected() {
        for html in ["<p>A<img src=\"p.png\" style=\"display: table-cell\"/>B</p>",
                     "<table><tr><td>A</td><img src=\"p.png\" style=\"display: table-cell\"/></tr></table>",
                     "<p><svg width=\"9\" height=\"9\" style=\"display: table\"><image href=\"p.png\"/></svg></p>"] {
            let result = scan("<html><body>" + html + "</body></html>")
            #expect(!result.supported, "\(html)")
            #expect(result.unsupportedFeatures.contains(.table), "\(html)")
        }
        let inCell = scan("<html><body><table><tr><td><img src=\"p.png\" style=\"display: block\"/></td></tr></table></body></html>")
        #expect(inCell.supported, "\(inCell.unsupportedFeatures)")
    }

    /// A caption is laid out as a block, so its `text-indent` is judged as a block's.
    @Test func aCaptionsUnsupportedIndentIsRejected() {
        for mode: ReaderWritingMode in [.horizontal, .verticalRTL] {
            let result = scan("<html><body><table><caption style=\"text-indent: 1vh\">T</caption>"
                + "<tr><td>N</td></tr></table></body></html>", writingMode: mode)
            #expect(!result.supported, "\(mode)")
            let indented = scan("<html><body><table><caption style=\"text-indent: 2em\">T</caption>"
                + "<tr><td>N</td></tr></table></body></html>", writingMode: mode)
            #expect(indented.supported, "\(mode): \(indented.unsupportedFeatures)")
        }
    }

    /// A row in a cell's content gets the anonymous table CSS 2.1 §17.2.1 puts around it.
    @Test func aRowInACellGetsATable() {
        let result = scan("<html><body><table><tr><td><div style=\"display: table-row\">N</div></td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// The collapsing border model is laid out (`BrowserTableCollapseTests`).
    @Test func borderCollapseIsAdmitted() {
        let result = scan(simpleTable, css: ["table { border-collapse: collapse }"])
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// Text a table holds gets an anonymous row and cell (CSS 2.1 §17.2.1), as an XHTML
    /// chapter's table keeps it in WKWebView: the XML parser lifts nothing out of a table.
    @Test func textInATableGetsACell() {
        let result = scan("<html><body><table>stray<tr><td>A</td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    @Test func captionIsAdmitted() {
        let result = scan("<html><body><table><caption>C</caption><tr><td>A</td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// A caption, a column or a column group outside a table gets the anonymous table
    /// CSS 2.1 §17.2.1 puts around it (what a column holds is never rendered).
    @Test func tablePartsOutsideATableGetATable() {
        for display in ["table-caption", "table-column", "table-column-group"] {
            let result = scan("<html><body><div style=\"display: \(display)\">C</div></body></html>")
            #expect(result.supported, "\(display): \(result.unsupportedFeatures)")
        }
    }

    @Test func colgroupIsAdmitted() {
        let result = scan("<html><body><table><colgroup><col/></colgroup><tr><td>A</td></tr></table></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    /// Around plain content an inline-table is one anonymous cell, laid out
    /// as an inline-block; with rows of its own it is a table on the line.
    @Test func inlineTableAroundPlainContentIsAdmitted() {
        let result = scan(
            "<html><body><div class=\"t\"><span>x</span></div></body></html>",
            css: [".t { display: inline-table }"]
        )
        #expect(result.supported, "\(result.unsupportedFeatures)")
        let structured = scan(
            "<html><body><div class=\"t\"><div class=\"r\"><div class=\"c\">x</div></div></div></body></html>",
            css: [".t { display: inline-table } .r { display: table-row } .c { display: table-cell }"]
        )
        #expect(structured.supported, "\(structured.unsupportedFeatures)")
    }

    /// A cell outside a table gets the anonymous row and table CSS gives it.
    @Test func strayCellOutsideTableIsAdmitted() {
        let result = scan("<html><body><div style=\"display: table-cell\">x</div></body></html>")
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }

    @Test func elementInsideRowGroupIsFosteredOutByTheParser() {
        // HTML5 tree construction foster-parents non-row elements out of a row
        // group before the cascade ever runs, exactly like a browser — the
        // style tree only ever holds conforming structure, so this is supported.
        let result = scan("<html><body><table><tbody><div>x</div></tbody></table></body></html>")
        #expect(result.supported)
    }

    /// Rows run from right to left on the transposed axes (`VerticalTableTests`).
    @Test func verticalWritingModeTakesTables() {
        let result = scan(simpleTable, writingMode: .verticalRTL)
        #expect(result.supported, "\(result.unsupportedFeatures)")
    }
}
