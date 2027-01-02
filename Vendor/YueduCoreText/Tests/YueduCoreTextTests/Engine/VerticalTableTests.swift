import Testing
import UIKit
import CoreText
@testable import YueduCoreText

/// Tables in vertical-rl text, against WKWebView (iOS 27.2) on a 366 by 776 viewport,
/// `body { margin: 0 }`, PingFang SC 17px. A table lays out on the transposed axes as a
/// horizontal one does: its rows run from right to left, each row's cells from top to
/// bottom, `border-spacing` takes its first length down the page (the inline axis) and
/// its second across it, and a caption sits on the right, or on the left at the bottom.
/// WebKit's own geometry for table parts in vertical text is not reliable (a caption's
/// table reports its cells over the caption, a tbody past the viewport), so where it
/// disagrees with what WebKit paints, the numbers here are read from its snapshots.
@Suite("vertical tables") @MainActor
struct VerticalTableTests {
    private func layout(_ body: String, css: String, images: [String: UIImage] = [:]) async throws -> [PageFragments] {
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 776, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let html = "<html lang=\"ja\"><body>\(body)</body></html>"
        let sheet = "html{font-size:17px} body{margin:0} p{margin:0;line-height:1.75} " + css
        let scan = BrowserLayoutCapabilityScanner.scan(html: html, cssTexts: [sheet], writingMode: .verticalRTL)
        #expect(scan.supported, "\(scan.unsupportedFeatures)")
        let doc = BrowserLayoutDocument(html: html, cssTexts: [sheet], config: config, imageLoader: { images[$0] })
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 776))
        // Every line is shaped for a vertical line: its runs carry vertical glyph forms.
        let verticalForms = kCTVerticalFormsAttributeName as String
        let horizontal = BrowserLayoutTestSupport.allTextFragments(pages).filter { fragment in
            guard let line = fragment.ctLine else { return true }
            let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
            return !runs.contains { run in
                ((CTRunGetAttributes(run) as NSDictionary)[verticalForms] as? Bool) == true
            }
        }
        #expect(horizontal.isEmpty, "text shaped as horizontal lines: \(horizontal.map(\.sourceRange))")
        return pages
    }

    /// Each cell's border box on a page, in paint order (row by row).
    private func cells(_ page: PageFragments) -> [CGRect] {
        var rects: [CGRect] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where fill.borderTop.width > 0: rects.append(fill.rect.rawValue)
                case .group(let group): walk(group)
                default: break
                }
            }
        }
        walk(page.fragments)
        return rects
    }

    private func close(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.5) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    private static let bordered = "table { border-spacing: 0 } td, th { border: 1px solid #000; padding: 0 }"

    @Test("Rows run from right to left, cells down the page; spacing is inline then block")
    func rowsAndSpacing() async throws {
        let pages = try await layout("<table><tr><td>一</td><td>二</td></tr><tr><td>三</td><td>四</td></tr></table>",
                                     css: "table { border-spacing: 3px 10px } td { border: 1px solid #000; padding: 0 }")
        let expected = [CGRect(x: 329, y: 3, width: 27, height: 19), CGRect(x: 329, y: 25, width: 27, height: 19),
                        CGRect(x: 292, y: 3, width: 27, height: 19), CGRect(x: 292, y: 25, width: 27, height: 19)]
        let found = cells(try #require(pages.first))
        #expect(found.count == 4 && zip(found, expected).allSatisfy { close($0, $1) }, "\(found)")
    }

    @Test("Viewport units in border-spacing resolve against the page: 2vh down it, 1vw across")
    func spacingInViewportUnits() async throws {
        let pages = try await layout("<table><tr><td>一</td><td>二</td></tr><tr><td>三</td><td>四</td></tr></table>",
                                     css: "table { border-spacing: 2vh 1vw } td { border: 1px solid #000; padding: 0 }")
        // 2vh = 15.52 between cells down the page, 1vw = 3.66 between rows across it.
        let expected = [CGRect(x: 335.34, y: 15.52, width: 27, height: 19), CGRect(x: 335.34, y: 50.04, width: 27, height: 19),
                        CGRect(x: 304.68, y: 15.52, width: 27, height: 19), CGRect(x: 304.68, y: 50.04, width: 27, height: 19)]
        let found = cells(try #require(pages.first))
        #expect(found.count == 4 && zip(found, expected).allSatisfy { close($0, $1) }, "\(found)")
    }

    @Test("A cell spanning rows covers their columns; its content is centred across them")
    func rowSpan() async throws {
        let pages = try await layout(
            "<table><tr><td rowspan='2'>縦結合</td><td>一</td></tr><tr><td>二</td></tr><tr><td>三</td><td>四</td></tr></table>",
            css: "table { border-spacing: 0 } td { border: 1px solid #000; padding: 1px }")
        let found = cells(try #require(pages.first))
        let expected = [CGRect(x: 308, y: 0, width: 58, height: 55), CGRect(x: 337, y: 55, width: 29, height: 21),
                        CGRect(x: 308, y: 55, width: 29, height: 21), CGRect(x: 279, y: 0, width: 29, height: 55),
                        CGRect(x: 279, y: 55, width: 29, height: 21)]
        #expect(found.count == 5 && zip(found, expected).allSatisfy { close($0, $1) }, "\(found)")
        let spanned = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first).rect.rawValue
        #expect(abs(spanned.midX - 337) < 0.5, "middle-aligned across the two rows: \(spanned)")
    }

    @Test("vertical-align places a cell's content across the page")
    func cellAlignment() async throws {
        let pages = try await layout(
            "<table><tr><td>長い長い内容</td><td style='vertical-align:middle'>中</td><td style='vertical-align:bottom'>下</td><td valign='top'>上</td></tr></table>",
            css: Self.bordered + " td { width: 80px }")
        let text = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(text.count == 4, "\(text)")
        guard text.count == 4 else { return }
        #expect(abs(text[1].minX - 312.5) < 0.5, "middle: \(text[1])")
        #expect(abs(text[2].minX - 285) < 0.5, "bottom is the left: \(text[2])")
        #expect(abs(text[3].minX - 340) < 0.5, "top is the right: \(text[3])")
    }

    @Test("A caption sits on the right, or on the left at the bottom, as wide as the table")
    func captions() async throws {
        let pages = try await layout(
            "<table><caption>表の見出し</caption><tr><td>一</td><td>二</td></tr></table><table><caption style='caption-side:bottom'>下の見出し</caption><tr><td>一</td><td>二</td></tr></table>",
            css: Self.bordered)
        let found = cells(try #require(pages.first))
        let text = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(found.count == 4, "\(found)")
        guard found.count == 4, text.count == 10 else { Issue.record("\(text)"); return }
        // The first caption's three lines, then its row; the second table's row, then its caption.
        #expect(text[0].minX > text[1].minX && text[2].minX >= found[0].maxX - 0.5, "caption right of the row: \(text) \(found)")
        #expect(found[2].maxX <= found[0].minX + 0.5, "\(found)")
        #expect(text[7].maxX <= found[2].minX + 0.5, "bottom caption after its row: \(text) \(found)")
        // Centred down a table two cells long.
        #expect(abs(text[2].midY - (found[0].minY + found[1].maxY) / 2) < 0.5, "\(text[2]) \(found)")
    }

    @Test("Text in a cell, a caption, a table in a cell and an inline table is set in vertical lines")
    func textInTablesIsVertical() async throws {
        let pages = try await layout(
            "<table><caption>「見出し」</caption><tr><td>外の表、<table><tr><td>内の表。</td></tr></table></td></tr></table><p>行内<span style='display:inline-table'><span style='display:table-row'><span style='display:table-cell'>表</span></span></span>。</p>",
            css: Self.bordered)
        #expect(BrowserLayoutTestSupport.allTextFragments(pages).count >= 5)
    }

    @Test("A block picture in a cell makes its column as long as the picture is tall")
    func pictureInACell() async throws {
        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 40, height: 160), color: .red)
        let pages = try await layout(
            "<table><tr><td><img src='p.png' style='display:block'/></td><td>文</td></tr></table>",
            css: Self.bordered, images: ["p.png": picture])
        let image = try #require(BrowserLayoutTestSupport.allImageFragments(pages).first).rect.rawValue
        #expect(abs(image.width - 40) < 0.5 && abs(image.height - 160) < 0.5, "\(image)")
        let found = cells(try #require(pages.first))
        #expect(found.count == 2 && abs(found[0].height - 162) < 0.5, "the column holds the picture: \(found)")
    }

    @Test("A table with a caption takes a viewport-unit length down the page, and its caption with it")
    func captionedTableInViewportUnits() async throws {
        let pages = try await layout("<table style='height:50vh'><caption>見出し</caption><tr><td>一</td><td>二</td></tr></table>",
                                     css: Self.bordered)
        let found = cells(try #require(pages.first))
        // 50vh of a 776pt page: 388 down it, split between the two cells.
        #expect(found.count == 2 && abs(found[0].height + found[1].height - 388) < 0.5, "\(found)")
        let caption = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first).rect.rawValue
        #expect(abs(caption.midY - 194) < 1, "centred down the table: \(caption)")
    }

    @Test("A captioned table squeezed to the page keeps its viewport-unit margins")
    func captionedTableMarginsInViewportUnits() async throws {
        let long = String(repeating: "長い内容の表の文字", count: 12)
        let pages = try await layout("<table style='margin:10vh 0'><caption>見出し</caption><tr><td>\(long)</td></tr></table>",
                                     css: Self.bordered)
        let page = try #require(pages.first)
        let cell = try #require(cells(page).first)
        // 10vh of a 776pt page above and below: the table runs from 77.6 to 698.4.
        #expect(abs(cell.minY - 77.6) < 0.5 && abs(cell.maxY - 698.4) < 0.5, "\(cell)")
    }

    @Test("A header group comes first and a footer group last, whatever their order in the source")
    func rowGroups() async throws {
        let pages = try await layout(
            "<table><tfoot><tr><td>脚</td></tr></tfoot><tbody><tr><td>本体</td></tr></tbody><thead><tr><th>頭</th></tr></thead></table>",
            css: Self.bordered)
        let text = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(text.count == 3 && text[0].minX > text[1].minX && text[1].minX > text[2].minX, "頭, 本体, 脚 from the right: \(text)")
    }

    @Test("Sizes: down the page a percentage resolves, across it it is auto; viewport units turn")
    func sizes() async throws {
        let pages = try await layout(
            "<table style='width:50%'><tr><td>一</td><td>二</td></tr></table><table style='height:50%'><tr><td>一</td><td>二</td></tr></table><table style='width:30vw'><tr><td>一</td></tr></table><table style='height:200px'><tr><td style='height:40%'>一</td><td>二</td></tr></table>",
            css: Self.bordered)
        let found = cells(try #require(pages.first))
        #expect(found.count == 7, "\(found)")
        guard found.count == 7 else { return }
        #expect(abs(found[0].width - 27) < 0.5, "width: 50% across the page is auto: \(found[0])")
        #expect(abs(found[2].height + found[3].height - 388) < 0.5, "height: 50% of the page's height: \(found)")
        // `width: 30vw` makes the table 109.8 across: the next one starts there. (WebKit
        // stretches the row to it; the row here keeps its own width, as in horizontal text.)
        #expect(abs(found[5].maxX - (found[2].minX - 109.8)) < 0.5, "width: 30vw: \(found)")
        #expect(abs(found[5].height - 80) < 0.5 && abs(found[6].height - 120) < 0.5, "40% of a 200px table: \(found)")
    }

    @Test("A table longer than a page goes on to the next page by whole rows")
    func longTable() async throws {
        let rows = (1...40).map { "<tr><td>第\($0)行</td><td>内容</td></tr>" }.joined()
        let pages = try await layout("<table>\(rows)</table><p>後</p>", css: Self.bordered)
        #expect(pages.count >= 4, "\(pages.count)")
        for page in pages.prefix(3) {
            let found = cells(page)
            #expect(!found.isEmpty && found.allSatisfy { $0.minX >= -0.5 && $0.maxX <= 366.5 }, "page \(page.index): \(found)")
        }
        // Thirteen 27pt rows fill a 366pt page; the fourteenth starts the next.
        #expect(cells(pages[0]).count == 26 && abs((cells(pages[1]).first?.maxX ?? 0) - 366) < 0.5, "\(cells(pages[1]).prefix(2))")
    }

    @Test("Separated borders and spacing in a chapter, as S026 writes them")
    func fixtureTable() async throws {
        let pages = try await layout("""
            <p>次の表は縦書きの表である。</p>
            <table><tr><th>名前</th><th>生年</th><th>没年</th></tr><tr><td>夏目漱石</td><td>一八六七</td><td>一九一六</td></tr></table>
            """, css: "table { margin: 0 1em; border-spacing: 3px; } td, th { border: 1px solid #333; padding: 2px; }")
        let found = cells(try #require(pages.first))
        // WebKit: the first row's cells at x 285.25, 31 wide; 74, 74 and 74 long from y 3,
        // 3 apart (its colspan row aside, which this table leaves out).
        #expect(found.count == 6, "\(found)")
        guard found.count == 6 else { return }
        #expect(close(found[0], CGRect(x: 285.25, y: 3, width: 31, height: 74)), "\(found[0])")
        #expect(abs(found[1].minY - 80) < 0.5 && abs(found[3].minX - 251.25) < 0.5, "\(found)")
    }
}
