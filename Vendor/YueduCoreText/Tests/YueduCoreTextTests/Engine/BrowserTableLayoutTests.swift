import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import YueduCoreText

/// Automatic table layout (CSS 2.1 §17, separated borders): column sizing,
/// shrink-to-fit centering, colspan, cell vertical alignment, border-spacing,
/// header/footer reordering and pagination across rows.
struct BrowserTableLayoutTests {

    private let resetCSS = """
        body { margin: 0; padding: 0; line-height: 1; }
        table { border-spacing: 0; margin: 0; }
        td, th { padding: 0; line-height: 1; }
        """

    private func texts(_ html: String, css: String, width: CGFloat = 400, height: CGFloat = 800) async throws
        -> [TextFragment]
    {
        let (pages, _) = try await BrowserLayoutTestSupport.layout(html, cssTexts: [css], width: width, height: height)
        return BrowserLayoutTestSupport.allTextFragments(pages)
    }

    private func fills(_ pages: [PageFragments]) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let f): result.append(f)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        for page in pages { walk(page.fragments) }
        return result
    }

    @Test func twoColumnsRespectExplicitWidth() async throws {
        let css = resetCSS + "\n.w { width: 100px; }"
        let found = try await texts(
            "<html><body><table><tr><td class=\"w\">A</td><td>B</td></tr></table></body></html>",
            css: css
        )
        #expect(found.count == 2)
        #expect(abs(found[0].rect.rawValue.minX - 0) < 0.5)
        #expect(abs(found[0].rect.rawValue.minY - 0) < 0.5)
        #expect(abs(found[1].rect.rawValue.minX - 100) < 0.5)
        #expect(abs(found[1].rect.rawValue.minY - 0) < 0.5)
    }

    @Test func autoWidthTableShrinkWrapsAndCenters() async throws {
        let css = resetCSS + "\n.c { margin-left: auto; margin-right: auto; }"
        let found = try await texts(
            "<html><body><table class=\"c\"><tr><td>AAA</td><td>BBB</td></tr></table></body></html>",
            css: css
        )
        #expect(found.count == 2)
        let contentWidth = found[0].rect.rawValue.width + found[1].rect.rawValue.width
        #expect(abs(found[0].rect.rawValue.minX - (400 - contentWidth) / 2) < 1)
        #expect(abs(found[1].rect.rawValue.maxX - (400 + contentWidth) / 2) < 1)
    }

    @Test func colspanCellSpansAndCentersAcrossColumns() async throws {
        let css = resetCSS + "\n.w { width: 100px; } .ctr { text-align: center; }"
        let found = try await texts(
            """
            <html><body><table>
            <tr><td colspan="2" class="ctr">H</td></tr>
            <tr><td class="w">A</td><td>B</td></tr>
            </table></body></html>
            """,
            css: css
        )
        #expect(found.count == 3)
        let (h, a, b) = (found[0], found[1], found[2])
        let spanCenter = (100 + b.rect.rawValue.width) / 2
        #expect(abs((h.rect.rawValue.minX + h.rect.rawValue.width / 2) - spanCenter) < 1)
        // The spanned row is single-line tall, so the second row starts at 17.
        #expect(abs(a.rect.rawValue.minY - 17) < 0.5)
        #expect(abs(b.rect.rawValue.minX - 100) < 0.5)
    }

    @Test func cellVerticalAlignmentWithinRow() async throws {
        let css = resetCSS + "\n.top { vertical-align: top; } .bot { vertical-align: bottom; }"
        let found = try await texts(
            """
            <html><body><table><tr>
            <td>L1<br>L2</td><td>M</td><td class="top">T</td><td class="bot">B</td>
            </tr></table></body></html>
            """,
            css: css
        )
        let visible = found.filter { $0.rect.rawValue.width > 0 }
        #expect(visible.count == 5)
        // Row height is 2 lines = 34: top at 0, middle at 8.5, bottom at 17.
        #expect(abs(visible[0].rect.rawValue.minY - 0) < 0.5)
        #expect(abs(visible[1].rect.rawValue.minY - 17) < 0.5)
        #expect(abs(visible[2].rect.rawValue.minY - 8.5) < 0.75)
        #expect(abs(visible[3].rect.rawValue.minY - 0) < 0.5)
        #expect(abs(visible[4].rect.rawValue.minY - 17) < 0.5)
    }

    /// `valign` on a cell, a row or a row group is a hint for
    /// `vertical-align` (HTML §15.3.8): rows and cells take their group's,
    /// as WebKit's UA sheet makes them inherit it, and author CSS wins over it.
    @Test func valignAttributesAlignCells() async throws {
        func tops(_ table: String, css: String = "") async throws -> [CGFloat] {
            let found = try await texts("<html><body>\(table)</body></html>", css: resetCSS + css)
            return found.filter { $0.rect.rawValue.width > 0 }.map(\.rect.rawValue.minY)
        }
        // Row height is 2 lines = 34: top at 0, middle at 8.5, bottom at 17.
        let cell = try await tops("<table><tr><td>L1<br>L2</td><td valign=\"TOP\">T</td><td valign=\"bottom\">B</td><td>M</td></tr></table>")
        #expect(cell.count == 5)
        #expect(abs(cell[2] - 0) < 0.5 && abs(cell[3] - 17) < 0.5 && abs(cell[4] - 8.5) < 0.75, "\(cell)")
        let row = try await tops("<table><tr valign=\"top\"><td>L1<br>L2</td><td>T</td><td valign=\"bottom\">B</td></tr></table>")
        #expect(abs(row[2] - 0) < 0.5 && abs(row[3] - 17) < 0.5, "\(row)")
        let group = try await tops("<table><tbody valign=\"bottom\"><tr><td>L1<br>L2</td><td>B</td></tr></tbody></table>")
        #expect(abs(group[2] - 17) < 0.5, "\(group)")
        let authored = try await tops("<table><tr><td>L1<br>L2</td><td valign=\"top\">M</td></tr></table>",
                                      css: "td { vertical-align: middle; }")
        #expect(abs(authored[2] - 8.5) < 0.75, "\(authored)")
        let unknown = try await tops("<table><tr><td>L1<br>L2</td><td valign=\"center\">M</td></tr></table>")
        #expect(abs(unknown[2] - 8.5) < 0.75, "\(unknown)")
    }

    /// XHTML gives a row written straight in a table no tbody; WebKit's
    /// html.css centres its cells all the same (`table > tr { vertical-align:
    /// middle }`). S027 chapter 1.
    @Test func cellsOfARowStraightInAnXHTMLTableAreCentred() async throws {
        let found = try await texts(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\">"
                + "<head><title>t</title></head><body><table><tr><td>L1<br/>L2</td><td>M</td></tr></table>"
                + "<table><tr valign=\"bottom\"><td>L1<br/>L2</td><td>B</td></tr></table></body></html>",
            css: resetCSS + "\ntable > tr > td + td { color: red; }")
        let visible = found.filter { $0.rect.rawValue.width > 0 }
        #expect(visible.count == 6)
        #expect(abs(visible[2].rect.rawValue.minY - 8.5) < 0.75, "\(visible[2].rect)")
        #expect(abs(visible[5].rect.rawValue.minY - visible[3].rect.rawValue.minY - 17) < 0.5, "\(visible[5].rect)")
    }

    @Test func superAndSubCellsAlignLikeBaseline() async throws {
        // On a cell, super/sub act as baseline (CSS 2.1 §17.5.3): a line of
        // text starts at the row's top beside a middle-aligned two-line cell,
        // and is not raised.
        let css = resetCSS + "\n.sup { vertical-align: super; } .sub { vertical-align: sub; }"
        let found = try await texts(
            """
            <html><body><table><tr>
            <td>L1<br>L2</td><td class="sup">P</td><td class="sub">B</td>
            </tr></table></body></html>
            """,
            css: css
        )
        let visible = found.filter { $0.rect.rawValue.width > 0 }
        #expect(visible.count == 4)
        #expect(abs(visible[2].rect.rawValue.minY - 0) < 0.5, "\(visible[2].rect)")
        #expect(abs(visible[3].rect.rawValue.minY - 0) < 0.5, "\(visible[3].rect)")
    }

    /// Cells aligned on the baseline, as cells of rows made with `display`
    /// are, put their first lines on one baseline, whatever their font size or
    /// top padding; the row is tall enough for the deepest of them below it.
    @Test func baselineCellsShareTheirFirstLinesBaseline() async throws {
        let css = resetCSS + """

            .t { display: table; } .r { display: table-row; } .c { display: table-cell; }
            .big { font-size: 34px; } .pad { padding-top: 10px; }
            """
        let result = try await BrowserLayoutTestSupport.layout(
            "<html><body><div class=\"t\"><div class=\"r\"><div class=\"c big\">BIG</div>"
                + "<div class=\"c\">small<br/>more</div><div class=\"c pad\">padded</div></div></div>"
                + "<p>AFTER</p></body></html>",
            cssTexts: [css], width: 400, height: 800)
        func fragment(_ text: String) throws -> TextFragment {
            try #require(BrowserLayoutTestSupport.fragment(text, in: result), "\(text)")
        }
        let big = try fragment("BIG"), small = try fragment("small"), padded = try fragment("padded")
        let more = try fragment("more"), after = try fragment("AFTER")
        #expect(abs(small.baselineY - big.baselineY) < 0.5, "\(big.baselineY) \(small.baselineY)")
        #expect(abs(padded.baselineY - big.baselineY) < 0.5, "\(big.baselineY) \(padded.baselineY)")
        #expect(big.rect.rawValue.minY < small.rect.rawValue.minY, "the big line starts higher")
        #expect(after.rect.rawValue.minY >= more.rect.rawValue.maxY - 0.5, "the row holds the second line: \(more.rect) \(after.rect)")
    }

    /// A cell that starts with a table takes its first row's baseline (CSS
    /// 2.1 §17.5.3), not the first line in that table's first cell, which may
    /// sit above it.
    @Test func aCellStartingWithATableTakesItsFirstRowsBaseline() async throws {
        let css = resetCSS + """

            .t { display: table; } .r { display: table-row; } .c { display: table-cell; }
            .tiny { font-size: 10px; vertical-align: top; } .huge { font-size: 34px; }
            """
        let result = try await BrowserLayoutTestSupport.layout(
            "<html><body><div class=\"t\"><div class=\"r\"><div class=\"c\">"
                + "<div class=\"t\"><div class=\"r\"><div class=\"c tiny\">tiny</div><div class=\"c huge\">HUGE</div></div></div>"
                + "</div><div class=\"c\">side</div></div></div></body></html>",
            cssTexts: [css], width: 400, height: 800)
        func fragment(_ text: String) throws -> TextFragment {
            try #require(BrowserLayoutTestSupport.fragment(text, in: result), "\(text)")
        }
        let huge = try fragment("HUGE"), tiny = try fragment("tiny"), side = try fragment("side")
        #expect(abs(side.baselineY - huge.baselineY) < 0.5, "\(huge.baselineY) \(side.baselineY)")
        #expect(abs(side.baselineY - tiny.baselineY) > 5, "\(tiny.baselineY) \(side.baselineY)")
    }

    /// A table with a caption is as wide as its share of the block it is in,
    /// and an auto margin centres that width: the block resolves the margins
    /// once the width is known.
    @Test func aCaptionedTableIsCentredAtItsOwnWidth() async throws {
        let css = resetCSS + """

            .box { padding: 0 50px; } .w { width: 50%; margin: 0 auto; }
            """
        let result = try await BrowserLayoutTestSupport.layout(
            "<html><body><div class=\"box\"><table class=\"w\"><caption>cap</caption>"
                + "<tr><td>cell</td></tr></table></div></body></html>",
            cssTexts: [css], width: 400, height: 800)
        let cell = try #require(BrowserLayoutTestSupport.fragment("cell", in: result))
        #expect(abs(cell.rect.rawValue.minX - 125) < 0.5, "\(cell.rect)")
    }

    private static func rect(of text: String, in document: BrowserScrollDocument) -> CGRect? {
        let source = document.sourceText as NSString
        for item in document.displayList.items {
            guard case .text(let found) = item, found.sourceRange.length > 0,
                  NSMaxRange(found.sourceRange) <= source.length,
                  source.substring(with: found.sourceRange) == text else { continue }
            return found.rect.rawValue
        }
        return nil
    }

    /// Scroll mode shapes only the lines in view. A cell aligned on the
    /// baseline is measured whole all the same: its first line, and the row's
    /// height with it, do not depend on which of its lines are in view.
    @MainActor
    @Test func baselineCellsKeepTheirRowInScrollMode() throws {
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 10)
        let lines: String = (0..<5).map { "line \($0)" }.joined(separator: "<br/>")
        let paragraph = String(repeating: "filler text ", count: 20)
        let filler: String = (0..<300).map { "<p>\($0) \(paragraph)</p>" }.joined()
        var html = "<html><body style=\"margin:0;font-size:10px;line-height:1\">"
        html += "<div style=\"display:table\"><div style=\"display:table-row\">"
        html += "<div style=\"display:table-cell;font-size:30px\">BIG</div><div style=\"display:table-cell\">"
        html += lines + "</div></div></div>"
        html += "<p style=\"margin:0\">aftermark</p>" + filler + "</body></html>"
        let input = HTMLLayoutDocument(html: html, configuration: config)
        let eager = try input.prepareContinuous(validateCapabilities: false).makeDocument()
        let expected = try #require(Self.rect(of: "aftermark", in: eager))
        let session = try input.makeViewportSession()
        _ = try session.layout(in: CGRect(x: 0, y: 0, width: 320, height: 1200))
        // From the second cell's fourth line down: the first cell and the
        // second's first lines are out of view.
        let window = try session.layout(in: CGRect(x: 0, y: expected.minY - 15, width: 320, height: 1200))
        let found = try #require(Self.rect(of: "aftermark", in: window))
        #expect(abs(found.minY - expected.minY) < 0.5, "\(expected) \(found)")
    }

    @Test func borderSpacingSeparatesCellsAndRows() async throws {
        let css = """
            body { margin: 0; padding: 0; line-height: 1; }
            table { border-spacing: 10px 4px; margin: 0; }
            td { padding: 0; line-height: 1; }
            .w { width: 100px; }
            """
        let found = try await texts(
            """
            <html><body><table>
            <tr><td class="w">A</td><td>B</td></tr>
            <tr><td class="w">C</td><td>D</td></tr>
            </table></body></html>
            """,
            css: css
        )
        #expect(found.count == 4)
        #expect(abs(found[0].rect.rawValue.minX - 10) < 0.5)
        #expect(abs(found[1].rect.rawValue.minX - 120) < 0.5)
        #expect(abs(found[0].rect.rawValue.minY - 4) < 0.5)
        #expect(abs(found[2].rect.rawValue.minY - (4 + 17 + 4)) < 0.5)
    }

    @Test func viewportHeightsSizeCellsAndTables() async throws {
        let bodies = [
            "<table><tr><td style=\"height: 50vh\">A</td></tr><tr><td>B</td></tr></table>",
            "<table style=\"height: 50vh\"><tr><td>A</td></tr></table><p style=\"margin: 0;\">B</p>",
        ]
        for body in bodies {
            let found = try await texts("<html><body>\(body)</body></html>", css: resetCSS, height: 800)
            #expect(found.count == 2)
            #expect(abs(found[1].rect.rawValue.minY - 400) < 0.5)
        }
    }

    @Test func footerGroupRendersAfterBody() async throws {
        let (pages, doc) = try await BrowserLayoutTestSupport.layout(
            """
            <html><body><table>
            <tfoot><tr><td>FOOT</td></tr></tfoot>
            <tbody><tr><td>BODY</td></tr></tbody>
            <thead><tr><td>HEAD</td></tr></thead>
            </table></body></html>
            """,
            cssTexts: [resetCSS], width: 400, height: 800
        )
        let found = BrowserLayoutTestSupport.allTextFragments(pages)
        #expect(found.count == 3)
        #expect(abs(found[0].rect.rawValue.minY - 0) < 0.5)
        #expect(abs(found[1].rect.rawValue.minY - 17) < 0.5)
        #expect(abs(found[2].rect.rawValue.minY - 34) < 0.5)
        let ns = doc.lastSourceText as NSString
        let joined = found.map { $0.sourceRange.length > 0 ? ns.substring(with: $0.sourceRange) : "" }.joined()
        #expect(joined == "HEADBODYFOOT")
    }

    /// A footer group written before the body, as HTML 4 had it, is drawn
    /// last: on a table over several pages its text is on the last page, and
    /// every page start still finds its page.
    @Test func aFooterWrittenFirstKeepsPageStarts() async throws {
        var rows = ""
        for index in 1...10 { rows += "<tr><td>R\(index)</td></tr>" }
        let (pages, doc) = try await BrowserLayoutTestSupport.layout(
            "<html><body><table><tfoot><tr><td>FOOT</td></tr></tfoot><tbody>\(rows)</tbody></table></body></html>",
            cssTexts: [resetCSS], width: 400, height: 60)
        #expect(pages.count > 2)
        BrowserLayoutTestSupport.expectEachPageStartFindsItsPage(pages, sourceText: doc.lastSourceText)
    }

    /// A row's and a row group's backgrounds paint under each of their cells,
    /// as WebKit paints them: the spacing between the cells shows the table's
    /// background, and the cell's own paints over them.
    @Test func rowBackgroundsPaintUnderEachCell() async throws {
        let css = resetCSS + """

            .w { width: 100px; } table { border-spacing: 4px; }
            tbody { background-color: #00ff00; } tr.bg { background-color: #ff0000; }
            td.own { background-color: #0000ff; }
            """
        let (pages, _) = try await BrowserLayoutTestSupport.layout(
            "<html><body><table><tbody><tr class=\"bg\"><td class=\"w\">A</td><td class=\"w own\">B</td></tr></tbody></table></body></html>",
            cssTexts: [css], width: 400, height: 800
        )
        func rgb(_ color: UIColor) -> [Int] {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return [red, green, blue].map { Int(($0 * 255).rounded()) }
        }
        let painted = fills(pages)
        // Every fill is one cell's: none is wider than a cell or lies in the spacing.
        #expect(painted.allSatisfy { abs($0.rect.rawValue.width - 100) < 0.5 }, "\(painted.map(\.rect))")
        let first = painted.filter { abs($0.rect.rawValue.minX - 4) < 0.5 }.map { rgb($0.color) }
        let second = painted.filter { abs($0.rect.rawValue.minX - 108) < 0.5 }.map { rgb($0.color) }
        #expect(first == [[0, 255, 0], [255, 0, 0]])
        #expect(second == [[0, 255, 0], [255, 0, 0], [0, 0, 255]])
    }

    @Test func paginationSplitsBetweenRows() async throws {
        var rows = ""
        for index in 1...10 { rows += "<tr><td class=\"w\">R\(index)</td><td>X</td></tr>" }
        let css = resetCSS + "\n.w { width: 100px; }"
        let (pages, doc) = try await BrowserLayoutTestSupport.layout(
            "<html><body><table>\(rows)</table></body></html>",
            cssTexts: [css], width: 400, height: 60
        )
        #expect(pages.count == 4)
        let lastPageText = BrowserLayoutTestSupport.visibleText(
            [try #require(pages.last)], sourceText: doc.lastSourceText)
        #expect(lastPageText.contains("R10"))
    }

    @Test func linksInsideCellsStayTappable() async throws {
        let found = try await texts(
            "<html><body><table><tr><td><a href=\"chapter1.xhtml\">GO</a></td></tr></table></body></html>",
            css: resetCSS
        )
        #expect(found.count == 1)
        #expect(found[0].linkTarget == "chapter1.xhtml")
    }

    @Test func cellTextIndentApplies() async throws {
        let css = resetCSS + "\n.i { text-indent: 20px; }"
        let found = try await texts(
            "<html><body><table><tr><td class=\"i\">A</td><td>B</td></tr></table></body></html>",
            css: css
        )
        #expect(found.count == 2)
        #expect(abs(found[0].rect.rawValue.minX - 20) < 0.5)
    }
}
