import CoreGraphics
import Foundation
import Testing
import UIKit

@testable import YueduCoreText

/// `position: absolute` inside a positioned block: a label pinned by `top` or `bottom`
/// and `left` or `right`. Any absolutely positioned box used to send its
/// chapter to the host's fallback. The panel below is a book's own (a row of
/// a character sheet: name, bar, score), and the numbers are WebKit's for it
/// (iOS 27.2): the name 5 from the row's left edge and 15 below its top, the
/// score's 22px box 8 from the right edge, the bar where the padding leaves it.
struct PositionedLayoutTests {

    private let css = """
    body { margin: 0; padding: 0; } p { margin: 0; }
    .item { margin: 6px 0; padding: 8px 30px 8px 80px; background: #fff; position: relative; }
    .name { font-size: 12px; position: absolute; left: 5px; top: 15px; width: 75px; height: 14px; line-height: 14px; }
    .score { font-size: 13px; font-weight: bold; position: absolute; right: 8px; top: 15px; width: 22px; height: 14px;
             line-height: 14px; text-align: center; }
    .bar { width: 100%; height: 14px; background: #ced4da; }
    """
    private let row = "<div class=\"item\"><div class=\"name\">创意</div><div class=\"bar\"></div><div class=\"score\">7</div></div><p>after</p>"

    private func layout(_ body: String, css extra: String = "", width: CGFloat = 350) async throws -> [PageFragments] {
        try await BrowserLayoutTestSupport.layout("<html><body>\(body)</body></html>", cssTexts: [css + extra],
                                                  width: width, height: 800).0
    }

    private func scan(_ body: String, css: String, writingMode: ReaderWritingMode = .horizontal) -> BrowserLayoutCapabilityResult {
        BrowserLayoutCapabilityScanner.scan(html: "<html><head></head><body>\(body)</body></html>", cssTexts: [css],
                                            writingMode: writingMode)
    }

    @Test func labelsArePinnedByTheirInsetsAndTakeNoRoom() async throws {
        let pages = try await layout(row)
        let texts = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(texts.count == 3)
        let name = texts[0], score = texts[1], after = texts[2]
        #expect(abs(name.minX - 5) < 0.5, "\(name)")
        // The 14px line box starts 15 below the row's padding edge (the row's top, at 6).
        #expect(abs(name.midY - (6 + 15 + 7)) < 1, "\(name)")
        // Centred in the 22px box whose right edge is 8 from the row's.
        #expect(abs(score.midX - (350 - 8 - 11)) < 0.5, "\(score)")
        #expect(abs(score.midY - (6 + 15 + 7)) < 1, "\(score)")
        // The row is as tall as its bar and padding: 6 + 30 + 6.
        #expect(abs(after.minY - 42) < 0.5, "\(after)")
    }

    @Test func aFlexLabelKeepsItsPlace() async throws {
        let flex = ".name { display: flex; align-items: center; } .score { display: inline-flex; align-items: center; justify-content: center; }"
        let plain = BrowserLayoutTestSupport.allTextFragments(try await layout(row)).map(\.rect.rawValue)
        let flexed = BrowserLayoutTestSupport.allTextFragments(try await layout(row, css: flex)).map(\.rect.rawValue)
        #expect(flexed.count == 3)
        #expect(abs(flexed[0].minX - plain[0].minX) < 0.5)
        #expect(abs(flexed[1].midX - plain[1].midX) < 0.5)
        #expect(abs(flexed[2].minY - plain[2].minY) < 0.5)
    }

    @Test func borderBoxWidthAndHeightIncludePaddingAndBorders() throws {
        let css = """
        .a, .b { width: 200px; height: 60px; padding: 10px 20px; border: 5px solid #000; margin: 0; }
        .b { box-sizing: border-box; }
        """
        let config = BrowserLayoutConfig(renderWidth: 350, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        let document = BrowserLayoutDocument(
            html: "<html><body><div class=\"a\">x</div><div class=\"b\">y</div></body></html>",
            cssTexts: ["body { margin: 0 }" + css], config: config, imageLoader: { _ in nil })
        let root = try document.makeLayout(containerSize: CGSize(width: 350, height: 800)).rootBox
        func all(_ box: BlockBox) -> [BlockBox] { [box] + box.children.flatMap(all) }
        let boxes = all(root).filter { $0.borders.left == 5 }
        #expect(boxes.count == 2)
        #expect(boxes[0].frame.rawValue.size == CGSize(width: 250, height: 90))
        #expect(boxes[1].frame.rawValue.size == CGSize(width: 200, height: 60))
        #expect(boxes[1].contentSize == CGSize(width: 150, height: 30))
    }

    @Test func aFlexLabelIsAdmitted() {
        let flex = ".name { display: flex; align-items: center; } .score { display: inline-flex; align-items: center; justify-content: center; }"
        #expect(scan(row, css: css + flex).supported)
    }

    /// A panel's title sits in its thick top border: the insets count from the
    /// padding edge, and a box with no width is as wide as its text.
    @Test func aBoxWithNoWidthShrinksToItsTextAndCountsFromThePaddingEdge() async throws {
        let panel = """
        .panel { width: 300px; border: 1px solid #999; border-top: 22px solid #dcdcdc; padding: 18px 19px;
                 position: relative; box-sizing: border-box; }
        .title { position: absolute; left: 8px; top: -16px; font-size: 11px; line-height: 1; }
        .close { position: absolute; right: 8px; top: -16px; font-size: 12px; line-height: 1; }
        """
        let pages = try await layout("<div class=\"panel\"><div class=\"title\">系统载入</div><div class=\"close\">×</div><p>content</p></div>", css: panel)
        let texts = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(texts.count == 3)
        #expect(abs(texts[0].minX - (1 + 8)) < 0.5, "\(texts[0])")
        #expect(abs(texts[0].midY - (22 - 16 + 5.5)) < 1, "\(texts[0])")
        #expect(abs(texts[1].maxX - (300 - 1 - 8)) < 0.5, "\(texts)")
        // The content starts under the border and padding, as if the two were not there.
        #expect(abs(texts[2].minX - 20) < 0.5)
        #expect(texts[2].minY >= 22 + 18 - 0.5)
    }

    @Test func aPercentageWidthIsOfThePaddingBox() async throws {
        let fill = """
        .wrap { position: relative; padding: 0 50px; height: 14px; }
        .fill { position: absolute; top: 0; left: 0; height: 14px; width: 50%; background: #20c997; font-size: 11px;
                line-height: 14px; text-align: center; }
        """
        let pages = try await layout("<div class=\"wrap\"><div class=\"fill\">半</div></div>", css: fill)
        let half = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first).rect.rawValue
        // Half of 350, starting at the padding edge: centred on 87.5.
        #expect(abs(half.midX - 87.5) < 0.5, "\(half)")
    }

    /// In vertical text the box is placed on the canonical axes: `right` from the panel's
    /// right padding edge, `top` from its top one.
    @Test func aBoxPinnedByTopAndRightInVerticalText() async throws {
        let body = "<div class=\"panel\"><p>文字</p><div class=\"pin\">甲</div></div>"
        let css = "body { margin: 0; line-height: 1; font-size: 20px; } p { margin: 0; }"
            + " .panel { position: relative; padding: 20px; } .pin { position: absolute; top: 5px; right: 7px; }"
        var config = BrowserLayoutConfig(renderWidth: 400, renderHeight: 800, rootFontSize: 20,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let doc = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>", cssTexts: [css], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 400, height: 800))
        let texts = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(texts.count == 2, "\(texts)")
        guard texts.count == 2 else { return }
        // The paragraph inside the padding; the pinned box at the panel's top right.
        #expect(abs(texts[0].maxX - 380) < 0.5 && abs(texts[0].minY - 20) < 0.5, "\(texts)")
        #expect(abs(texts[1].maxX - 393) < 0.5 && abs(texts[1].minY - 5) < 0.5, "\(texts)")
    }

    /// Pinned by `bottom`, the box is placed once its containing block's height is known; in
    /// vertical text a box pinned by `left` is, on the canonical axes.
    @Test func aBoxPinnedByBottom() async throws {
        let body = "<div class=\"panel\"><p>文字</p><p>文字</p><div class=\"pin\">甲</div></div>"
        let css = "body { margin: 0; line-height: 1; font-size: 20px; } p { margin: 0; }"
            + " .panel { position: relative; padding: 20px; } .pin { position: absolute; bottom: 5px; right: 7px; }"
        let pages = try await layout(body, css: css)
        let texts = BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        #expect(texts.count == 3, "\(texts)")
        guard texts.count == 3 else { return }
        // The panel's padding box is 20 + 40 + 20 tall: the box's bottom 5 above it.
        #expect(abs(texts[2].maxY - 75) < 0.5, "\(texts)")

        var config = BrowserLayoutConfig(renderWidth: 400, renderHeight: 800, rootFontSize: 20,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let doc = BrowserLayoutDocument(
            html: "<html><body>\(body)</body></html>",
            cssTexts: [css.replacingOccurrences(of: "bottom: 5px; right: 7px", with: "top: 7px; left: 5px")],
            config: config)
        let vertical = BrowserLayoutTestSupport.allTextFragments(
            try await doc.renderPages(containerSize: CGSize(width: 400, height: 800))).map(\.rect.rawValue)
        #expect(vertical.count == 3, "\(vertical)")
        guard vertical.count == 3 else { return }
        // The panel spans 400 − (20 + 40 + 20) = 320 to 400 across the page: the box's left 5 in.
        #expect(abs(vertical[2].minX - 325) < 0.5 && abs(vertical[2].minY - 7) < 0.5, "\(vertical)")
    }

    /// Pinned by `top` and `bottom` with no height, a box spans between them; in vertical text
    /// by `right` and `left`, across the page.
    @Test func aBoxPinnedByBothSidesSpansBetweenThem() async throws {
        let body = "<div class=\"panel\"><p>文字</p><p>文字</p><div class=\"pin\">甲</div></div>"
        let css = "body { margin: 0; line-height: 1; font-size: 20px; } p { margin: 0; }"
            + " .panel { position: relative; padding: 20px; } .pin { position: absolute; background: #ccc; }"
        func fills(_ pages: [PageFragments]) -> [CGRect] {
            func walk(_ fragments: [Fragment]) -> [CGRect] {
                fragments.flatMap { fragment -> [CGRect] in
                    switch fragment {
                    case .fill(let fill): return [fill.rect.rawValue]
                    case .group(let children): return walk(children)
                    default: return []
                    }
                }
            }
            return pages.flatMap { walk($0.fragments) }
        }
        let horizontal = try await layout(body, css: css + " .pin { top: 5px; bottom: 15px; left: 0; }")
        // The panel's padding box is 20 + 40 + 20 = 80 tall: the box from 5 to 65.
        let box = try #require(fills(horizontal).last)
        #expect(abs(box.minY - 5) < 0.5 && abs(box.height - 60) < 0.5, "\(box)")

        var config = BrowserLayoutConfig(renderWidth: 400, renderHeight: 800, rootFontSize: 20,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let doc = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>",
                                        cssTexts: [css + " .pin { right: 5px; left: 15px; top: 0; }"], config: config)
        let vertical = try #require(fills(try await doc.renderPages(containerSize: CGSize(width: 400, height: 800))).last)
        // The panel spans 320 to 400 across the page: the box from 335 to 395.
        #expect(abs(vertical.minX - 335) < 0.5 && abs(vertical.width - 60) < 0.5, "\(vertical)")

        // A box pinned by `bottom` in a layer stretched so is placed at the layer's bottom.
        let layered = "<div class=\"panel\"><p>文字</p><p>文字</p><div class=\"layer\"><div class=\"pin\">甲</div></div></div>"
        let pages = try await layout(layered, css: css + " .layer { position: absolute; top: 0; bottom: 0; left: 0; right: 0; }"
            + " .pin { bottom: 0; left: 0; }")
        let label = try #require(BrowserLayoutTestSupport.allTextFragments(pages).last).rect.rawValue
        #expect(abs(label.maxY - 80) < 0.5, "\(label)")
    }

    /// Shrinking to its text, a box takes no more than the containing block leaves after the
    /// side it is pinned by.
    @Test func aBoxShrinksWithinWhatItsInsetLeaves() async throws {
        let body = "<div class=\"panel\"><p>文字</p><div class=\"pin\">甲乙丙丁戊</div></div>"
        let css = "body { margin: 0; line-height: 1; font-size: 20px; } p { margin: 0; }"
            + " .panel { position: relative; width: 100px; } .pin { position: absolute; left: 30px; top: 0; }"
        let texts = BrowserLayoutTestSupport.allTextFragments(try await layout(body, css: css))
            .filter { $0.rect.rawValue.minX > 29 }.map(\.rect.rawValue)
        // Five 20px characters in 70: two lines.
        #expect(Set(texts.map { Int($0.minY.rounded()) }).count == 2, "\(texts)")
        #expect(texts.allSatisfy { $0.maxX <= 100.5 }, "\(texts)")
    }

    /// Pinned by one side, a box shrinks to its text; in vertical text it is as long down the
    /// column as its text, not the panel's height.
    @Test func aBoxPinnedByOneSideShrinksInVerticalText() async throws {
        let body = "<div class=\"panel\"><p>文字文字文字文字</p><div class=\"pin\">甲乙</div></div>"
        let css = "body { margin: 0; line-height: 1; font-size: 20px; } p { margin: 0; }"
            + " .panel { position: relative; padding: 20px; } .pin { position: absolute; bottom: 5px; right: 7px; background: #ccc; }"
        var config = BrowserLayoutConfig(renderWidth: 400, renderHeight: 800, rootFontSize: 20,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let doc = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>", cssTexts: [css], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 400, height: 800))
        func fills(_ fragments: [Fragment]) -> [FillFragment] {
            fragments.flatMap { fragment -> [FillFragment] in
                switch fragment {
                case .fill(let fill): return [fill]
                case .group(let children): return fills(children)
                default: return []
                }
            }
        }
        let pin = try #require(BrowserLayoutTestSupport.allTextFragments(pages).last).rect.rawValue
        let fill = try #require(pages.flatMap { fills($0.fragments) }.last).rect.rawValue
        // Two characters down the column, its bottom 5 above the panel's padding edge (800 − 5),
        // its right 7 in from the page's right.
        #expect(abs(fill.height - 40) < 0.5, "\(fill)")
        #expect(abs(fill.maxY - 795) < 0.5 && abs(fill.maxX - 393) < 0.5, "\(fill)")
        #expect(abs(pin.maxY - 795) < 0.5, "\(pin)")
    }

    @Test func admissionFollowsWhatIsLaidOut() {
        let item = "<div class=\"item\"><div class=\"name\">a</div><div class=\"bar\"></div></div>"
        #expect(scan(item, css: css).supported)
        // Its containing block is further up than its parent.
        #expect(!scan(item, css: css + ".item { position: static; }").supported)
        // Its place would be where the flow left it.
        #expect(!scan(item, css: css + ".name { top: auto; }").supported)
        #expect(!scan(item, css: css + ".name { left: auto; }").supported)
        #expect(!scan(item, css: css + ".name { top: 10%; }").supported)
        #expect(!scan(item, css: css + ".name { top: auto; bottom: 10%; }").supported)
        #expect(!scan(item, css: css + ".name { bottom: 10%; }").supported)
        // Pinned by its bottom, it comes after the flow it is placed below, so pages, walked in
        // the document's order, do not turn at it before that flow is set.
        let last = "<div class=\"item\"><div class=\"bar\"></div><div class=\"name\">a</div></div>"
        #expect(scan(last, css: css + ".name { top: auto; bottom: 4px; }").supported)
        #expect(!scan(item, css: css + ".name { top: auto; bottom: 4px; }").supported)
        // Nor a positioned box after it, which may stand above it.
        let labels = "<div class=\"item\"><div class=\"bar\"></div><div class=\"name\">a</div><div class=\"score\">b</div></div>"
        #expect(!scan(labels, css: css + ".name { top: auto; bottom: 0; }").supported)
        #expect(scan(labels, css: css + ".score { top: auto; bottom: 0; }").supported)
        // A percentage in a sum is a percentage.
        #expect(!scan(item, css: css + ".name { top: calc(10% + 2px); }").supported)
        #expect(!scan(item, css: css + ".name { left: auto; right: calc(50% + 5px); }", writingMode: .verticalRTL).supported)
        // Among lines of text.
        #expect(!scan("<div class=\"item\">text<div class=\"name\">a</div></div>", css: css).supported)
        #expect(!scan(item, css: css + ".name { position: fixed; }").supported)
        // In vertical text `left` and `right` are across the page, the canonical bottom and
        // top, and `top` and `bottom` the canonical left and right.
        #expect(scan(last, css: css, writingMode: .verticalRTL).supported)
        #expect(!scan(item, css: css, writingMode: .verticalRTL).supported)
        #expect(scan(item, css: css + ".name { left: auto; right: 5px; }", writingMode: .verticalRTL).supported)
        #expect(!scan(last, css: css + ".name { left: 10%; }", writingMode: .verticalRTL).supported)
        #expect(!scan(item, css: css + ".name { left: 10%; right: 5px; }", writingMode: .verticalRTL).supported)
        #expect(!scan(item, css: css + ".name { top: auto; }", writingMode: .verticalRTL).supported)
        // Hidden, it is not laid out at all.
        #expect(scan(item, css: css + ".item { position: static; } .name { display: none; }").supported)
    }

    @Test func scrollModePlacesTheLabelsToo() throws {
        let config = BrowserLayoutConfig(renderWidth: 350, renderHeight: 600, rootFontSize: 17)
        let input = HTMLLayoutDocument(html: "<html><body>\(row)</body></html>", css: [css], configuration: config)
        func rects(_ document: BrowserScrollDocument) -> [CGRect] {
            document.displayList.items.compactMap { item -> CGRect? in
                guard case .text(let text) = item, text.sourceRange.length > 0 else { return nil }
                return text.rect.rawValue
            }
        }
        let eager = rects(try input.prepareContinuous(validateCapabilities: true).makeDocument())
        let demanded = rects(try input.makeViewportSession().layout(in: CGRect(x: 0, y: 0, width: 350, height: 100_000)))
        #expect(eager.count == 3)
        #expect(demanded == eager)
        #expect(abs(try #require(eager.first).minX - 5) < 0.5)
    }
}
