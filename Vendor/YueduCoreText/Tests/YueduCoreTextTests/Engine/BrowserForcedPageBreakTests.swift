import Testing
import UIKit
@testable import YueduCoreText

/// Author page breaks (`BrowserLayoutConfig.honorsPageBreaks`): a box with `break-before: page`
/// starts a new page when content is on the page before it, in the flow of the page only. A break
/// never ends a page with nothing on it, never stretches the page before it, and breaks the same
/// pages from the session and the batch path.
@MainActor
struct BrowserForcedPageBreakTests {
    private static let size = CGSize(width: 300, height: 400)
    private static let insets = UIEdgeInsets(top: 20, left: 16, bottom: 30, right: 16)
    /// Paragraphs as a reader sets them: no margin of their own, 段距 after each.
    private static let css = "p { margin: 0; } .b { break-before: page; } .a { break-after: page; }"

    private static func config(
        honorsPageBreaks: Bool = true, bottomJustify: Bool = false, writingMode: ReaderWritingMode = .horizontal,
        centersSinglePage: Bool = false
    ) -> BrowserLayoutConfig {
        BrowserLayoutConfig(
            renderWidth: size.width - insets.left - insets.right,
            renderHeight: size.height - insets.top - insets.bottom,
            rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"],
            textColor: .black,
            backgroundColor: .white,
            contentInsets: insets,
            lineSpacing: 6,
            paragraphSpacing: 8,
            writingMode: writingMode,
            bottomJustify: bottomJustify,
            centersSinglePage: centersSinglePage,
            honorsPageBreaks: honorsPageBreaks
        )
    }

    private static func pages(
        _ body: String, honorsPageBreaks: Bool = true, bottomJustify: Bool = false,
        writingMode: ReaderWritingMode = .horizontal, centersSinglePage: Bool = false,
        imageLoader: @escaping (String) -> UIImage? = { _ in nil }
    ) async throws -> [PageFragments] {
        let doc = BrowserLayoutDocument(
            html: "<html><body>\(body)</body></html>", cssTexts: [css],
            config: config(honorsPageBreaks: honorsPageBreaks, bottomJustify: bottomJustify, writingMode: writingMode,
                           centersSinglePage: centersSinglePage),
            imageLoader: imageLoader
        )
        return try await doc.renderPages(containerSize: size)
    }

    private static func texts(_ page: PageFragments) -> [TextFragment] {
        BrowserLayoutTestSupport.allTextFragments([page])
    }

    private static func fills(_ fragments: [Fragment]) -> [FillFragment] {
        fragments.flatMap { fragment -> [FillFragment] in
            switch fragment {
            case .fill(let fill): return [fill]
            case .group(let children): return fills(children)
            default: return []
            }
        }
    }

    private static func firstBaseline(_ page: PageFragments) -> CGFloat? {
        texts(page).map(\.baselineY).min()
    }

    private static func images(_ page: PageFragments) -> [ImageFragment] {
        page.fragments.compactMap { if case .image(let image) = $0 { return image } else { return nil } }
    }

    /// The source offset each page starts with.
    private static func starts(_ pages: [PageFragments]) -> [Int?] {
        pages.map { texts($0).map(\.sourceRange.location).min() }
    }

    private static let filler = String(
        repeating: "<p>換頁之前的段落，一行寫不完，要換到下一行。</p>", count: 3)

    @Test func theBoxStartsTheNextPageWhereAPageWouldEnd() async throws {
        let forced = try await Self.pages(Self.filler + "<p class=\"b\">換頁之後。</p>")
        try #require(forced.count == 2)
        #expect(forced.allSatisfy { !Self.texts($0).isEmpty })
        let after = try #require(Self.texts(forced[1]).first)
        #expect(after.sourceRange.location == Self.texts(forced[0]).map { NSMaxRange($0.sourceRange) }.max())

        // The first line after the break sits where the first line after a full page does.
        let unforced = try await Self.pages(String(repeating: Self.filler, count: 8))
        try #require(unforced.count >= 2)
        let natural = try #require(Self.firstBaseline(unforced[1]))
        let broken = try #require(Self.firstBaseline(forced[1]))
        #expect(abs(broken - natural) < 0.01)
    }

    @Test func offTheBoxFlowsOnAsWithoutTheProperty() async throws {
        let body = Self.filler + "<p class=\"b\">換頁之後。</p>"
        let off = try await Self.pages(body, honorsPageBreaks: false)
        let plain = try await Self.pages(Self.filler + "<p>換頁之後。</p>")
        #expect(off.count == 1)
        #expect(off.map { Self.texts($0).map(\.rect) } == plain.map { Self.texts($0).map(\.rect) })
    }

    @Test func aBreakBeforeAnyContentEndsNoPage() async throws {
        #expect(try await Self.pages("<p class=\"b\">第一段。</p><p>第二段。</p>").count == 1)
        // A hidden title draws nothing before it.
        #expect(try await Self.pages("<h1 style=\"display:none\">題</h1><p class=\"b\">第一段。</p>").count == 1)
    }

    @Test func aBreakWithNothingAfterItEndsNoPage() async throws {
        #expect(try await Self.pages("<p>一段。</p><p class=\"b\"></p>").count == 1)
        // A box's background goes on past where it ends no page either.
        let held = try await Self.pages(
            "<div style=\"background-color:#eee\"><p>一段。</p><p class=\"b\"></p></div>")
        #expect(held.count == 1)
    }

    @Test func breaksInARowEndOnePageEach() async throws {
        let empty = try await Self.pages("<p>一段。</p><p class=\"b\"></p><p class=\"b\">二段。</p>")
        #expect(empty.count == 2)
        #expect(empty.allSatisfy { !Self.texts($0).isEmpty })
        let three = try await Self.pages("<p>一段。</p><p class=\"b\">二段。</p><p class=\"b\">三段。</p>")
        #expect(three.count == 3)
        #expect(three.allSatisfy { Self.texts($0).count == 1 })
        // A box that starts a box breaking with it breaks once.
        #expect(try await Self.pages("<p>一段。</p><div class=\"b\"><p class=\"b\">二段。</p></div>").count == 2)
    }

    @Test func aBoxMadeInsideTheBoxDoesNotBreakAgain() async throws {
        // The words after a block in a box that breaks go in a box of their own.
        #expect(try await Self.pages("<p>一段。</p><div class=\"b\">二段<p>三段。</p>四段</div>").count == 2)
        // A table's caption goes with the table to the next page.
        let table = try await Self.pages(
            "<p>一段。</p><table class=\"b\"><caption>表題</caption><tr><td>格子</td></tr></table>")
        #expect(table.count == 2)
        #expect(Self.texts(table[1]).count == 2)
        // The background of a box with nothing in it starts no page.
        #expect(try await Self.pages(
            "<div style=\"background-color:#eee\"><p>一段。</p><p class=\"b\" style=\"background-color:#f00\"></p></div>"
        ).count == 1)
    }

    @Test func aBreakBeforeTheFirstChildIsTheParentsToo() async throws {
        // The box's background goes to the new page with its first child, none left below 一段.
        let pages = try await Self.pages(
            "<p>一段。</p><div style=\"background-color:#f00\"><p class=\"b\">二段。</p></div>")
        try #require(pages.count == 2)
        #expect(Self.fills(pages[0].fragments).isEmpty)
        #expect(Self.fills(pages[1].fragments).count == 1)
    }

    @Test func boxesBesideOthersDoNotBreak() async throws {
        let cells = "<table><tr><td>左格</td><td><p>右格</p><p class=\"b\">右格二</p></td></tr></table>"
        #expect(try await Self.pages("<p>一段。</p>" + cells).count == 1)
        let float = "<div style=\"float:left;width:60px\"><p>浮動</p><p class=\"b\">浮動二</p></div><p>旁邊。</p>"
        #expect(try await Self.pages("<p>一段。</p>" + float).count == 1)
        let flex = "<div style=\"display:flex\"><div>甲</div><div class=\"b\">乙</div></div>"
        #expect(try await Self.pages("<p>一段。</p>" + flex).count == 1)
        let inlineBlock = "<p>一段。<span style=\"display:inline-block\"><span>甲</span><span style=\"display:block\" class=\"b\">乙</span></span></p>"
        #expect(try await Self.pages(inlineBlock).count == 1)
    }

    @Test func aBoxBelowAFloatOrAnOverflowBreaks() async throws {
        // Content running past a box held one point high: the box after it starts below it.
        let overflow = "<p>一段。</p><div style=\"height:1px\"><p>溢出。</p></div>"
        let past = "<p class=\"b\" style=\"margin-top:100px\">之後。</p>"
        #expect(try await Self.pages(overflow + past.replacingOccurrences(of: "class=\"b\" ", with: "")).count == 1)
        let broken = try await Self.pages(overflow + past)
        #expect(broken.count == 2)
        #expect(broken.allSatisfy { !Self.texts($0).isEmpty })
        // A break inside the overflow breaks no page, nor keeps the one below it from breaking,
        // nor breaks at the chapter's end.
        let inside = "<p>一段。</p><div style=\"height:1px\"><p>溢出一。</p><p class=\"b\">溢出二。</p></div>"
        #expect(try await Self.pages(inside).count == 1)
        let both = try await Self.pages(inside + past)
        #expect(both.count == 2)
        #expect(Self.texts(try #require(both.last)).count == 1)
        // A float taller than a page: the box that clears it starts a page of its own.
        let tall = "<p>一段。</p><div style=\"float:left;width:60px\">"
            + String(repeating: "浮動的字", count: 20) + "</div><p>旁邊。</p>"
        let cleared = "<p class=\"b\" style=\"clear:both\">清除之後。</p>"
        let flowing = try await Self.pages(tall + cleared.replacingOccurrences(of: "class=\"b\" ", with: ""))
        let breaking = try await Self.pages(tall + cleared)
        try #require(flowing.count >= 2)
        #expect(breaking.count == flowing.count + 1)
        #expect(breaking.allSatisfy { !Self.texts($0).isEmpty })
        #expect(Self.texts(try #require(breaking.last)).count == 1)
    }

    @Test func theMarginAfterTheBreakIsKept() async throws {
        let plain = try await Self.pages("<p>一段。</p><p class=\"b\">二段。</p>")
        let spaced = try await Self.pages("<p>一段。</p><p class=\"b\" style=\"margin-top:40px\">二段。</p>")
        try #require(plain.count == 2 && spaced.count == 2)
        let top = try #require(Self.firstBaseline(plain[1]))
        let lowered = try #require(Self.firstBaseline(spaced[1]))
        #expect(abs(lowered - top - 40) < 0.01)
    }

    @Test func aMarginThatLeavesNoRoomIsNotKept() async throws {
        let top = try #require(Self.firstBaseline(try await Self.pages("<p>一段。</p><p class=\"b\">二段。</p>")[1]))
        let title = "<p style=\"margin:0\">二段。</p>"
        // Past the page's end, or so near it that no line fits below: the line, the box's
        // background, or what a box with padding starts with.
        for lead in ["340px", "2000px"] {
            for box in ["<p class=\"b\" style=\"margin-top:\(lead)\">二段。</p>",
                        "<p class=\"b\" style=\"margin-top:\(lead);background-color:#eee\">二段。</p>",
                        "<div class=\"b\" style=\"margin-top:\(lead);background-color:#eee\"><div>\(title)</div></div>"] {
                let pages = try await Self.pages("<p>一段。</p>" + box)
                try #require(pages.count == 2, "\(lead) \(box)")
                #expect(abs(try #require(Self.firstBaseline(pages[1])) - top) < 0.01, "\(lead) \(box)")
            }
        }
        // Past a box with nothing in it, and before the rows a spanning cell ties together.
        let past = try await Self.pages(
            "<p class=\"a\">一段。</p><div><div></div></div><p style=\"margin-top:340px\">二段。</p>")
        try #require(past.count == 2)
        #expect(abs(try #require(Self.firstBaseline(past[1])) - top) < 0.01)
        let rows = "<tr><td rowspan=\"2\">左</td><td>右一</td></tr><tr><td>右二</td></tr>"
        #expect(try await Self.pages(
            "<p class=\"a\">一段。</p><table style=\"margin-top:310px\">\(rows)</table>").count == 2)
        // A flex container's first line is what has to fit, not the whole of it.
        let column = "<div style=\"display:flex;flex-direction:column;margin-top:200px\">"
            + (1...6).map { "<div>第\($0)項</div>" }.joined() + "</div>"
        let stacked = try await Self.pages("<p class=\"a\">一段。</p>" + column)
        #expect(try #require(Self.firstBaseline(stacked[1])) - top > 199)
        // A picture that fits the page, but not below its margin.
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300)).image { _ in }
        let pages = try await Self.pages(
            "<p>一段。</p><div class=\"b\" style=\"margin-top:200px\"><img src=\"a.png\"/></div>",
            imageLoader: { _ in picture })
        try #require(pages.count == 2)
        let image = try #require(Self.images(pages[1]).first)
        #expect(abs(image.rect.rawValue.minY - Self.insets.top) < 1)
        #expect(abs(image.rect.rawValue.height - 300) < 0.01)
        // One that does fit below its margin keeps it.
        let lowered = try await Self.pages(
            "<p>一段。</p><div class=\"b\" style=\"margin-top:40px\"><img src=\"a.png\"/></div>",
            imageLoader: { _ in picture })
        #expect(abs(try #require(Self.images(lowered[1]).first).rect.rawValue.minY - Self.insets.top - 40) < 1)
    }

    @Test func aBreakAfterABoxStartsTheNextOnANewPage() async throws {
        let pages = try await Self.pages("<p class=\"a\">一段。</p><p>二段。</p><p>三段。</p>")
        try #require(pages.count == 2)
        #expect(Self.starts(pages) == [0, 3])
        #expect(Self.texts(pages[1]).count == 2)
        // The same page as a break before the next box makes, its margin kept.
        let after = try await Self.pages("<p class=\"a\">一段。</p><p style=\"margin-top:40px\">二段。</p>")
        let before = try await Self.pages("<p>一段。</p><p class=\"b\" style=\"margin-top:40px\">二段。</p>")
        #expect(after.map { Self.texts($0).map(\.rect) } == before.map { Self.texts($0).map(\.rect) })
        #expect(try await Self.pages("<p style=\"page-break-after:always\">一段。</p><p>二段。</p>").count == 2)
        #expect(try await Self.pages("<p class=\"a\" style=\"break-after:avoid\">一段。</p><p>二段。</p>").count == 1)
        #expect(try await Self.pages("<p class=\"a\">一段。</p><p>二段。</p>", honorsPageBreaks: false).count == 1)
        #expect(try await Self.pages("<p class=\"a\">一段。</p><p>二段。</p>", writingMode: .verticalRTL).count == 2)
    }

    @Test func aBreakAfterEndsNoPageWithNothingOnEitherSide() async throws {
        // Nothing after it, or only a box with nothing in it.
        #expect(try await Self.pages("<p>一段。</p><p class=\"a\">二段。</p>").count == 1)
        #expect(try await Self.pages("<p class=\"a\">一段。</p><p></p>").count == 1)
        // Nothing before it.
        #expect(try await Self.pages("<div class=\"a\"></div><p>一段。</p>").count == 1)
        // The empty box books break with.
        let empty = try await Self.pages("<p>一段。</p><div class=\"a\"></div><p>二段。</p>")
        #expect(empty.count == 2)
        // After one box and before the next: one page ended.
        #expect(try await Self.pages("<p class=\"a\">一段。</p><p class=\"b\">二段。</p>").count == 2)
        #expect(try await Self.pages("<p class=\"a\">一段。</p><div class=\"a\"></div><p>二段。</p>").count == 2)
    }

    @Test func aBreakAfterTheLastChildIsTheParentsToo() async throws {
        // The parent's background and padding end on the page its last child ends.
        let pages = try await Self.pages(
            "<div style=\"background-color:#f00;padding-bottom:20px\"><p>一段。</p><p class=\"a\">二段。</p></div><p>三段。</p>")
        try #require(pages.count == 2)
        #expect(Self.texts(pages[0]).count == 2)
        #expect(Self.fills(pages[0].fragments).count == 1)
        #expect(Self.fills(pages[1].fragments).isEmpty)
        // Words after a block in the box go in a box of their own, which does not break again.
        #expect(try await Self.pages("<div class=\"a\">一段<p>二段。</p>三段</div><p>四段。</p>").count == 2)
        // A caption below the table stays with it.
        let table = try await Self.pages(
            "<table class=\"a\" style=\"caption-side:bottom\"><caption>表題</caption><tr><td>格子</td></tr></table><p>一段。</p>")
        try #require(table.count == 2)
        #expect(Self.texts(table[0]).count == 2)
        // Beside others it breaks nothing.
        let flex = "<div style=\"display:flex\"><div class=\"a\">甲</div><div>乙</div></div><p>一段。</p>"
        #expect(try await Self.pages(flex).count == 1)
        let float = "<p>一段。</p><div class=\"a\" style=\"float:left;width:60px\">浮動</div><p>旁邊。</p>"
        #expect(try await Self.pages(float).count == 1)
    }

    @Test func aFloatAfterTheBreakGoesWithTheTextBesideIt() async throws {
        let pages = try await Self.pages(
            "<p class=\"a\">一段。</p><div style=\"float:left;width:60px\">浮動</div><p>旁邊。</p>")
        try #require(pages.count == 2)
        #expect(Self.texts(pages[0]).count == 1)
        #expect(Self.texts(pages[1]).count == 2)
        #expect(Self.texts(pages[1]).allSatisfy { $0.rect.rawValue.minY >= Self.insets.top - 0.01 })
        // The box after the float asking for a break too: the same one.
        #expect(try await Self.pages(
            "<p class=\"a\">一段。</p><div style=\"float:left;width:60px\">浮動</div><p class=\"b\">旁邊。</p>").count == 2)
        // Out of the flow, a positioned box neither breaks nor keeps the box after it from breaking.
        let positioned = "<div style=\"position:absolute;top:0;left:0\">定位</div>"
        #expect(try await Self.pages(
            "<p>一段。</p><div style=\"position:relative\">" + positioned + "<p class=\"b\">二段。</p></div>").count == 2)
        #expect(try await Self.pages("<p class=\"a\">一段。</p>" + positioned + "<p>二段。</p>").count == 2)
        #expect(try await Self.pages("<p>一段。</p><div>" + positioned + "<p class=\"b\">二段。</p></div>").count == 2)
    }

    @Test func aMarginTheFirstChildSharesIsKeptOnce() async throws {
        let plain = try await Self.pages("<p>一段。</p><p class=\"b\">二段。</p>")
        let nested = try await Self.pages("<p>一段。</p><div><p class=\"b\" style=\"margin-top:40px\">二段。</p></div>")
        try #require(plain.count == 2 && nested.count == 2)
        let top = try #require(Self.firstBaseline(plain[1]))
        #expect(abs(try #require(Self.firstBaseline(nested[1])) - top - 40) < 0.01)
    }

    @Test func aChapterABreakDividesIsNotCentred() async throws {
        let divided = "<p>一段。</p><p class=\"b\">二段。</p>"
        let centred = try await Self.pages(divided, centersSinglePage: true)
        let plain = try await Self.pages(divided)
        #expect(centred.map { Self.texts($0).map(\.rect) } == plain.map { Self.texts($0).map(\.rect) })
        // A break that ends no page leaves the title page centred.
        let title = "<p class=\"b\">題名</p><p class=\"a\">作者</p>"
        let single = try await Self.pages(title, centersSinglePage: true)
        let unbroken = try await Self.pages(title, honorsPageBreaks: false, centersSinglePage: true)
        #expect(single.count == 1)
        #expect(single.map { Self.texts($0).map(\.rect) } == unbroken.map { Self.texts($0).map(\.rect) })
        #expect(try #require(Self.firstBaseline(single[0])) > 100)
    }

    @Test func thePageBeforeABreakIsNotStretched() async throws {
        let body = Self.filler + "<p class=\"b\">換頁之後。</p>"
        let natural = try await Self.pages(body)
        let justified = try await Self.pages(body, bottomJustify: true)
        try #require(natural.count == 2 && justified.count == 2)
        #expect(Self.texts(justified[0]).map(\.rect) == Self.texts(natural[0]).map(\.rect))
    }

    @Test func theCSS21SpellingBreaksAndOtherValuesDoNot() async throws {
        #expect(try await Self.pages("<p>一段。</p><p style=\"page-break-before:always\">二段。</p>").count == 2)
        #expect(try await Self.pages("<p>一段。</p><p style=\"break-before:right\">二段。</p>").count == 2)
        #expect(try await Self.pages("<p>一段。</p><p style=\"break-before:column\">二段。</p>").count == 1)
        #expect(try await Self.pages("<p>一段。</p><p class=\"b\" style=\"break-before:auto\">二段。</p>").count == 1)
        // Not inherited: the child of a box that breaks does not break again.
        #expect(try await Self.pages("<p>一段。</p><div class=\"b\"><p>二段。</p><p>三段。</p></div>").count == 2)
    }

    @Test func verticalWritingBreaksToo() async throws {
        let pages = try await Self.pages("<p>一段。</p><p class=\"b\">換頁之後。</p>", writingMode: .verticalRTL)
        try #require(pages.count == 2)
        #expect(Self.starts(pages) == [0, 3])
    }

    @Test func sessionAndBatchBreakTheSamePages() async throws {
        let body = Self.filler + "<p class=\"b\">換頁之後。</p>" + Self.filler
            + "<p class=\"a\">再換頁之前。</p><p>最後。</p><p class=\"b\"></p>"
        let batch = try await Self.pages(body)
        let session = BrowserLayoutSession(
            html: "<html><body>\(body)</body></html>", cssTexts: [Self.css], config: Self.config(),
            imageLoader: { _ in nil }, generation: 0
        )
        var incremental: [PageFragments] = []
        while let page = try await session.layoutNextPage() { incremental.append(page) }
        #expect(batch.count == 3)
        #expect(incremental.map { Self.texts($0).map(\.rect) } == batch.map { Self.texts($0).map(\.rect) })
    }

    @Test func aScrollColumnFlowsOn() throws {
        func items(_ body: String) throws -> [CGRect] {
            let doc = BrowserLayoutDocument(
                html: "<html><body>\(body)</body></html>", cssTexts: [Self.css], config: Self.config(),
                imageLoader: nil)
            let result = try doc.makeLayout(containerSize: Self.size)
            let scroll = BrowserScrollDocument.make(
                pipeline: result, contentWidth: Self.size.width - 32, contentInsets: Self.insets)
            return scroll.displayList.items.compactMap { item in
                if case .text(let text) = item { return text.rect.rawValue }
                return nil
            }
        }
        let broken = try items(Self.filler + "<p class=\"b\">換頁之後。</p>")
        let plain = try items(Self.filler + "<p>換頁之後。</p>")
        #expect(!broken.isEmpty)
        #expect(broken == plain)
    }
}
