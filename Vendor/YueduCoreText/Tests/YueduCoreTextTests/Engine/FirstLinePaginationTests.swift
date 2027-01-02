import Testing
import UIKit
@testable import YueduCoreText

/// No break falls between a box's content edge and its first line (CSS Fragmentation §4.1):
/// a box whose first line does not fit under its top goes to the next page whole, its border
/// and padding with it, as WebKit moves it. A bordered or padded box used to leave its top on
/// the page, a strip of background with nothing in it, and a 對話氣泡 its name alone.
@Suite("A box's top and its first line on one page")
@MainActor
struct FirstLinePaginationTests {
    private static let page = CGSize(width: 300, height: 200)

    private func layout(_ body: String, bottomJustify: Bool = false) async throws -> [PageFragments] {
        let config = BrowserLayoutConfig(
            renderWidth: Self.page.width, renderHeight: Self.page.height, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white,
            bottomJustify: bottomJustify)
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } p { margin: 0; }"]),
            configuration: config,
            imageLoader: { _ in UIGraphicsImageRenderer(size: CGSize(width: 100, height: 160)).image { _ in } })
        let session = try doc.makePageSession()
        try await session.finish()
        return session.completedPages
    }

    /// The boxes the chapter paints on a page, without the page background.
    private func boxes(on page: PageFragments) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: result.append(fill)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return result
    }

    private func images(on page: PageFragments) -> [ImageFragment] {
        var result: [ImageFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .image(let image): result.append(image)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return result
    }

    private func texts(on page: PageFragments) -> [TextFragment] {
        BrowserLayoutTestSupport.allTextFragments([page])
    }

    /// The box's own text, set in blue; the text before it is black.
    private func boxTexts(on page: PageFragments) -> [TextFragment] {
        texts(on: page).filter { text in
            var red: CGFloat = 0, blue: CGFloat = 0
            text.color.getRed(&red, green: nil, blue: &blue, alpha: nil)
            return blue > 0.5 && red < 0.5
        }
    }

    private static let boxText = "color: #0000FF; background-color: #CCCCCC"

    /// A line of text `top` high, then a box with `padding` above its one line.
    private func box(_ top: CGFloat, padding: CGFloat) -> String {
        "<div style=\"height: \(top)px; line-height: 20px\">前文</div>"
            + "<p style=\"padding-top: \(padding)px; \(Self.boxText)\">第一行</p>"
    }

    @Test("a box whose first line does not fit under its top goes to the next page whole")
    func boxMovesWithItsFirstLine() async throws {
        let pages = try await layout(box(160, padding: 30))
        try #require(pages.count == 2)
        #expect(boxes(on: pages[0]).isEmpty)
        let fill = try #require(boxes(on: pages[1]).first)
        let line = try #require(boxTexts(on: pages[1]).first)
        #expect(abs(fill.rect.minY) < 0.5)
        #expect(fill.fragmentPosition == .single)
        #expect(line.rect.rawValue.minY >= fill.rect.minY + 30 - 0.5)
    }

    @Test("a box whose first line fits under its top stays")
    func boxThatFitsStays() async throws {
        let pages = try await layout(box(100, padding: 30))
        #expect(pages.count == 1)
        let fill = try #require(boxes(on: pages[0]).first)
        #expect(abs(fill.rect.minY - 100) < 0.5)
    }

    @Test("a box whose top and first line fit no page breaks at its first line as before")
    func tallTopStillBreaks() async throws {
        let pages = try await layout(box(20, padding: 190))
        try #require(pages.count == 2)
        let first = try #require(boxes(on: pages[0]).first)
        #expect(abs(first.rect.minY - 20) < 0.5)
        #expect(first.fragmentPosition == .first)
        #expect(boxTexts(on: pages[0]).isEmpty)
        #expect(!boxTexts(on: pages[1]).isEmpty)
    }

    @Test("a box on a page showing nothing yet stays, and its inline picture shrinks to the room left")
    func pageShowingNothingKeepsTheBox() async throws {
        let pages = try await layout(
            "<div style=\"height: 60px\"></div><p style=\"background-color: #CCCCCC\"><img src=\"a.png\"></p>")
        try #require(pages.count == 1)
        let picture = try #require(images(on: pages[0]).first)
        #expect(picture.rect.minY >= 60 - 0.5)
        #expect(picture.rect.maxY <= Self.page.height + 0.5)
    }

    @Test("a first line pushed below a float breaks alone, the float's room left on the page")
    func firstLineBelowAFloatBreaksAlone() async throws {
        let pages = try await layout(
            "<div style=\"height: 90px; line-height: 20px\">前文</div>"
                + "<div style=\"float: left; width: 100%; height: 100px\"></div>"
                + "<p style=\"line-height: 20px; \(Self.boxText)\">第一行</p>")
        try #require(pages.count == 2)
        let line = try #require(boxTexts(on: pages[1]).first)
        #expect(line.rect.rawValue.minY < 0.5)
    }

    @Test("text running past a box held shorter than it keeps its page beside the next box's top")
    func overflowKeepsItsLines() async throws {
        let before = String(repeating: "<p>前段</p>", count: 10)
        let pages = try await layout(
            "<div style=\"height: 140px; line-height: 20px\">\(before)</div>"
                + "<p style=\"padding-top: 40px; line-height: 30px; \(Self.boxText)\">後段</p>")
        try #require(pages.count == 2)
        let plain = texts(on: pages[0]).count - boxTexts(on: pages[0]).count
        #expect(plain == 10)
        #expect(boxTexts(on: pages[0]).isEmpty)
        #expect(!boxTexts(on: pages[1]).isEmpty)
        #expect(texts(on: pages[1]).count == boxTexts(on: pages[1]).count)
    }

    @Test("底部對齊 leaves a page whose next box moved on with its first line as it is")
    func pageLeftForAMovingBoxIsNotStretched() async throws {
        let body = "<div style=\"line-height: 20px\">" + String(repeating: "<p>前文</p>", count: 8) + "</div>"
            + "<p style=\"padding-top: 30px; \(Self.boxText)\">第一行</p>"
        let natural = try await layout(body)
        let justified = try await layout(body, bottomJustify: true)
        try #require(natural.count == 2 && justified.count == 2)
        try #require(boxes(on: natural[0]).isEmpty, "the box did not move")
        let naturalTops = texts(on: natural[0]).map(\.rect.rawValue.minY)
        let justifiedTops = texts(on: justified[0]).map(\.rect.rawValue.minY)
        try #require(naturalTops.count == 8)
        #expect(zip(naturalTops, justifiedTops).allSatisfy { abs($0 - $1) < 0.01 })
    }
}
