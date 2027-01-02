import Testing
import UIKit
@testable import YueduCoreText

/// A margin adjoining an unforced page break is discarded (CSS Fragmentation §4.2),
/// whichever box it belongs to: the next box's block-start margin, or the previous
/// box's block-end margin that collapsed with it. Only the first was discarded, so a
/// page after a break began with the gap the previous box left under itself.
@Suite("Margins adjoining a page break")
@MainActor
struct BreakMarginTests {
    private static let page = CGSize(width: 300, height: 200)

    private func pages(_ body: String, css: String, paragraphSpacing: CGFloat = 0,
                       pageHeight: CGFloat = page.height) async throws -> [PageFragments] {
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 10), color: .gray)
        var config = BrowserLayoutConfig(
            renderWidth: Self.page.width, renderHeight: pageHeight, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.paragraphSpacing = paragraphSpacing
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } " + css]),
            configuration: config, imageLoader: { _ in image })
        let session = try doc.makePageSession()
        try await session.finish()
        return session.completedPages
    }

    /// The top of the highest thing a page draws: its text and its boxes.
    private func inkTop(_ page: PageFragments) -> CGFloat? {
        var tops: [CGFloat] = BrowserLayoutTestSupport.allTextFragments([page]).map(\.rect.minY)
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: tops.append(fill.rect.minY)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return tops.min()
    }

    private func expectEveryLaterPageStartsAtTop(_ pages: [PageFragments],
                                                 sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(pages.count > 2, sourceLocation: sourceLocation)
        for (index, page) in pages.enumerated().dropFirst() {
            let top = inkTop(page)
            #expect(top.map { $0 < 1 } ?? false, "page \(index) starts \(top.map { "\($0)" } ?? "empty")pt down",
                    sourceLocation: sourceLocation)
        }
    }

    @Test("a paragraph's block-end margin does not carry onto the next page")
    func blockEndMarginIsDiscarded() async throws {
        // Each box is 170pt and its margin 40pt on a 200pt page: every margin crosses
        // a break, 10pt of it onto the next page, then 20pt, and so on.
        let paragraph = "<p>每一段只有下邊距。</p>"
        expectEveryLaterPageStartsAtTop(try await pages(String(repeating: paragraph, count: 12),
                                                        css: "p { margin: 0 0 40px; height: 170px; }"))
    }

    @Test("a box drawn with nothing keeps its height after the break")
    func emptyBoxBetweenKeepsItsHeight() async throws {
        // The first box ends at 150pt, its margin at 190pt; the spacer runs to 220pt, so
        // 20pt of it is on the second page and the next paragraph starts below that.
        // The margin is above the spacer and is not the break's to discard there.
        let pages = try await pages("""
            <p style='height: 150px'>第一段。</p><div style='height: 30px'></div><p>第二段。</p>
            """, css: "p { margin: 0 0 40px; } div { margin: 0; }")
        #expect(pages.count == 2)
        let second = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(abs(second.rect.minY - 20) < 0.5, "the paragraph starts \(second.rect.minY)pt down")
    }

    /// The text on the second page, and how far down it starts.
    private func secondPageTop(_ body: String, css: String,
                               sourceLocation: SourceLocation = #_sourceLocation) async throws -> CGFloat {
        let pages = try await pages(body, css: css)
        #expect(pages.count == 2, sourceLocation: sourceLocation)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first,
                                sourceLocation: sourceLocation)
        return text.rect.minY
    }

    @Test("the next box's padding stays when the margin above it is discarded")
    func paddingAfterDiscardedMarginIsKept() async throws {
        // The margin runs from 170pt to 210pt, 10pt of it onto the second page; the
        // padding below it puts the text 30pt down. Only the 10pt of margin goes.
        let top = try await secondPageTop("""
            <p style='height: 170px; margin: 0 0 40px'>第一段。</p><div style='padding-top: 20px'><p>第二段。</p></div>
            """, css: "p { margin: 0; }")
        #expect(abs(top - 20) < 0.5, "the text starts \(top)pt down")
    }

    @Test("a margin inside a padding left on the previous page is discarded")
    func marginInsidePaddingOnPreviousPageIsDiscarded() async throws {
        // The div's padding runs from 100pt to 180pt; the paragraph's 40pt margin runs
        // onto the second page, where the text starts at the top.
        let top = try await secondPageTop("""
            <p style='height: 100px'>第一段。</p><div style='padding-top: 80px'><p style='margin-top: 40px'>第二段。</p></div>
            """, css: "p { margin: 0; }")
        #expect(abs(top) < 0.5, "the text starts \(top)pt down")
    }

    @Test("the margin before an empty box that opens a chapter goes with the leading margin")
    func leadingMarginBeforeEmptyBoxIsDiscarded() async throws {
        // A 210pt margin would leave the first page empty; it is discarded like any
        // leading margin, and the 10pt box keeps its height above the text.
        let pages = try await pages("<div style='margin-top: 210px; height: 10px'></div><p>正文。</p>",
                                    css: "p { margin: 0; }")
        let first = try #require(pages.first)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments([first]).first)
        #expect(abs(text.rect.minY - 10) < 0.5, "the text starts \(text.rect.minY)pt down")
    }

    @Test("an empty box taller than any length stops at the longest one")
    func hugeHeightIsClampedEndToEnd() async throws {
        // `height: 1e24px` resolves to WebKit's longest length, 33,554,431px; the text
        // after it is laid out on the last page instead of overflowing the page index.
        // (A tall page keeps the walk short: on a 200pt page it is 167,773 pages.)
        let pageHeight: CGFloat = 20_000
        let pages = try await pages("<div style='height: 1e24px; background: url(a.png)'></div><p>乙。</p>",
                                    css: "p { margin: 0; }", pageHeight: pageHeight)
        #expect(pages.count == Int((33_554_431 / pageHeight).rounded(.up)))
        #expect(pages.map(\.index) == Array(0..<pages.count))
        let last = try #require(pages.last)
        #expect(BrowserLayoutTestSupport.allTextFragments([last]).count == 1)
    }

    @Test("every page one step carries the walk over is delivered")
    func pagesCarriedOverAreDelivered() async throws {
        // The empty box runs over two whole pages; the session used to hand out the
        // first and skip the next.
        let pages = try await pages("<p>甲。</p><div style='height: 550px'></div><p>乙。</p>", css: "p { margin: 0; }")
        #expect(pages.map(\.index) == Array(0..<pages.count))
        #expect(pages.count == 3)
    }

    @Test("the reader's paragraph spacing crossing a break does not keep the next margin")
    func paragraphSpacingAcrossBreakDiscardsNextMargin() async throws {
        // The first paragraph's line ends near 175pt and the reader's 40pt of spacing
        // under it runs onto the second page; the second paragraph's 30pt margin is
        // discarded there, as it was before both sides of a break counted.
        let pages = try await pages("""
            <p><span style='display: inline-block; width: 10px; height: 170px'></span></p>\
            <p style='margin-top: 30px'>乙。</p>
            """, css: "p { margin: 0; }", paragraphSpacing: 40)
        #expect(pages.count == 2)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(text.rect.minY < 30, "the text starts \(text.rect.minY)pt down")
    }

    @Test("a max-height that does not hold the paragraph leaves its spacing a gap across a break")
    func paragraphSpacingUnderAnUnusedLimitDiscardsNextMargin() async throws {
        let pages = try await pages("""
            <p style='max-height: 1000px'><span style='display: inline-block; width: 10px; height: 170px'></span></p>\
            <p style='margin-top: 30px'>乙。</p>
            """, css: "p { margin: 0; }", paragraphSpacing: 40)
        #expect(pages.count == 2)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(text.rect.minY < 30, "the text starts \(text.rect.minY)pt down")
    }

    @Test("the reader's paragraph spacing at the bottom of a box crossing a break does not keep the next margin")
    func paragraphSpacingUnderABoxAcrossBreakDiscardsNextMargin() async throws {
        // The same, with each paragraph in a blockquote: the first quote ends with the
        // paragraph and its spacing, so the spacing reaching onto the second page is
        // still a gap, and the second quote's margin is discarded across it.
        let pages = try await pages("""
            <blockquote><p><span style='display: inline-block; width: 10px; height: 170px'></span></p></blockquote>\
            <blockquote style='margin-top: 30px'><p>乙。</p></blockquote>
            """, css: "p, blockquote { margin: 0; }", paragraphSpacing: 40)
        #expect(pages.count == 2)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(text.rect.minY < 30, "the text starts \(text.rect.minY)pt down")
    }

    @Test("a sibling ending where a paragraph's spacing ends keeps the margin after it")
    func siblingEndingWithTheSpacingKeepsTheNextMargin() async throws {
        // A coloured box pulled up over the paragraph's spacing ends where the spacing
        // ends, 10pt onto the second page. The spacing belongs to the paragraph, not to
        // its sibling: the box reaches onto the page, so the 30pt margin after it stays.
        let pages = try await pages("""
            <p><span style='display: inline-block; width: 10px; height: 170px'></span></p>\
            <div style='margin-top: -40px; min-height: 40px; background: #ccc'></div>\
            <p style='margin-top: 30px'>乙。</p>
            """, css: "p, div { margin-bottom: 0; } p { margin-top: 0; }", paragraphSpacing: 40)
        #expect(pages.count == 2)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(text.rect.minY > 35, "the text starts \(text.rect.minY)pt down")
    }

    @Test("a margin taller than a page ends at the break")
    func marginTallerThanAPageEndsAtTheBreak() async throws {
        // 500pt of margin under the first paragraph: the second starts the next page,
        // with no empty page between.
        let top = try await secondPageTop("<p style='margin-bottom: 500px'>甲。</p><p>乙。</p>",
                                          css: "p { margin: 0; }")
        #expect(abs(top) < 0.5, "the text starts \(top)pt down")
    }

    @Test("an absolutely positioned box ending below the page leaves the text after it on the page")
    func absoluteBoxEndDoesNotMoveTheText() async throws {
        let pages = try await pages("""
            <div style='position: relative'><div style='position: absolute; top: 0; left: 0; width: 100px; \
            height: 220px; background: url(a.png)'></div><p>正文。</p></div>
            """, css: "p { margin: 0; }")
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first)
        #expect(text.rect.minY >= 0 && text.rect.maxY <= Self.page.height)
        #expect(pages.first.map { BrowserLayoutTestSupport.allTextFragments([$0]).count } == 1)
    }

    @Test("a box of fixed height keeps the margin of its last child inside")
    func fixedHeightBoxKeepsItsChildsMargin() async throws {
        // The child's margin does not leave a box whose height is set, so nothing adjoins
        // the break: the next paragraph stays 20pt below the second page's top.
        let top = try await secondPageTop("""
            <div style='height: 220px'><p style='height: 220px; margin: 0 0 40px'>第一段。</p></div><p>第二段。</p>
            """, css: "p { margin: 0; } div { margin: 0; }")
        #expect(abs(top - 20) < 0.5, "the text starts \(top)pt down")
    }

    @Test("a row moved to the next page takes the margin above it as discarded")
    func movedRowSettlesTheMarginAbove() async throws {
        // The row does not fit under the first paragraph, so it starts the next page; its
        // items sit at its bottom. The margin above the row stays on the first page: taken
        // again from the first item's line, it lifted the second item's lines above the top.
        let pages = try await pages("""
            <p style='line-height: 160px; margin-bottom: 25px'>前</p>\
            <div style='display: flex; align-items: flex-end'><div>一</div><div>二<br>三<br>四</div></div><p>後</p>
            """, css: "p { margin: 0; } div { line-height: 20px; }")
        #expect(pages.count == 2)
        for text in BrowserLayoutTestSupport.allTextFragments(pages) {
            #expect(text.rect.minY > -0.5 && text.rect.maxY < Self.page.height + 0.5, "\(text.rect)")
        }
        let tops = BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).map(\.rect.minY)
        #expect(abs((tops.min() ?? -1) - 0) < 0.5, "\(tops)")
    }

    @Test("an absolutely positioned box keeps its place under a margin before it")
    func positionedBoxDoesNotTakeTheFlowsMargin() async throws {
        // The label is 240pt down its container, 40pt onto the second page. The margin
        // under the paragraph before it belongs to the flow; discarded at the label, it
        // lifted the label 25pt.
        let pages = try await pages("""
            <div style='position: relative; height: 300px'><p style='margin-bottom: 25px'>甲</p>\
            <div style='position: absolute; top: 240px; left: 0; line-height: 20px'>標</div></div>
            """, css: "p { margin: 0; line-height: 20px; }")
        #expect(pages.count == 2)
        let label = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
        #expect(abs(label.rect.minY - 40) < 0.5, "\(label.rect)")
    }

    @Test("a margin crossing a break is discarded with a positioned box after it")
    func positionedBoxKeepsTheMarginDiscardable() async throws {
        // The first paragraph ends at the page end and its margin crosses the break; the
        // label sits at the container's top. Placed, it took the margin away, so the next
        // paragraph started the second page 25pt down.
        for label in ["", "<div style='position: absolute; top: 0; left: 0'>標</div>"] {
            let pages = try await pages("""
                <div style='position: relative'><p style='padding-top: 180px; margin-bottom: 25px'>甲</p>\
                \(label)<p>乙</p></div>
                """, css: "p { margin: 0; line-height: 20px; } div { line-height: 20px; }")
            #expect(pages.count == 2)
            let next = try #require(BrowserLayoutTestSupport.allTextFragments(Array(pages.dropFirst())).first)
            #expect(abs(next.rect.minY) < 0.5, "\(label.isEmpty ? "without" : "with") the label: \(next.rect)")
        }
    }

    /// yesteryear: `hr.transition` paints only a centred image; once it painted, the
    /// page after it began with its 0.5em block-end margin.
    @Test("a rule painted with an image does not push the next page down")
    func paintedRuleMarginIsDiscarded() async throws {
        let section = "<p>一段文字，接著一條只畫背景圖的分隔線。</p><hr class='transition'/>"
        expectEveryLaterPageStartsAtTop(try await pages(String(repeating: section, count: 20), css: """
            p { margin: 0; }
            hr.transition { background: url('dots.png') no-repeat center; height: 1em; border: none; margin: 0.5em 0; }
            """))
    }

    @Test("a float that starts a page sits at its top, with the text beside it")
    func floatStartingAPageSitsAtItsTop() async throws {
        // The figure does not fit under the first paragraph: it starts the next page, and
        // the margin between the paragraphs, which the break falls in, is discarded. The
        // figure's own margin went with it.
        let body = """
        <p style="margin: 17px 0; height: 150px">上一段。</p>\
        <div style="float: right; width: 50%; margin: 17px 0"><img src="a.png" style="width: 100%; height: 120px"/></div>\
        <p style="margin: 17px 0">緊接在圖旁邊的這一段文字。</p>
        """
        let laid = try await pages(body, css: "")
        try #require(laid.count >= 2)
        let second = laid[1]
        var images: [CGFloat] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .image(let image) where !image.isBackgroundPaint: images.append(image.rect.minY)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(second.fragments)
        let text = BrowserLayoutTestSupport.allTextFragments([second]).map(\.rect.minY).min()
        #expect(images.first.map { $0 < 1 } ?? false, "figure at \(images)")
        #expect(text.map { $0 < 1 } ?? false, "text at \(text.map { "\($0)" } ?? "none")")
    }
}
