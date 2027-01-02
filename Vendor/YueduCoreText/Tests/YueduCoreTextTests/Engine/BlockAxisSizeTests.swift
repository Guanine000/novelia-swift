import Testing
import UIKit
@testable import YueduCoreText

/// Sizes resolved against the viewport and limits on the block axis, both ways, against
/// WKWebView (iOS 27.2) on a 366 by 776 viewport, `body { margin: 0 }`, PingFang SC 17px.
/// In vertical text the block axis runs across the page: `width`, `max-width` and their
/// percentages there are what `height`, `max-height` and theirs are in horizontal text.
@Suite("block-axis sizes") @MainActor
struct BlockAxisSizeTests {
    private func layout(_ body: String, css: String, vertical: Bool,
                        picture: CGSize = CGSize(width: 400, height: 300)) async throws -> [PageFragments] {
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 776, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = vertical ? .verticalRTL : .horizontal
        let html = "<html><body>\(body)</body></html>"
        let sheet = "html{font-size:17px} body{margin:0} p{margin:0} .t{background-color:#f00} .n{background-color:#00f} " + css
        let scan = BrowserLayoutCapabilityScanner.scan(html: html, cssTexts: [sheet], writingMode: config.writingMode)
        #expect(scan.supported, "\(css): \(scan.unsupportedFeatures)")
        let image = BrowserLayoutTestSupport.makeImage(size: picture, color: .gray)
        let doc = BrowserLayoutDocument(html: html, cssTexts: [sheet], config: config, imageLoader: { _ in image })
        return try await doc.renderPages(containerSize: CGSize(width: 366, height: 776))
    }

    /// The painted backgrounds, in order: the box under test (`.t`), then the next (`.n`).
    private func fills(_ pages: [PageFragments]) -> [CGRect] {
        var rects: [CGRect] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill): rects.append(fill.rect.rawValue)
                case .group(let group): walk(group)
                default: break
                }
            }
        }
        pages.prefix(1).forEach { walk($0.fragments) }
        return rects
    }

    private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.5) -> Bool { abs(a - b) < tolerance }

    private static let long = String(repeating: "縦書きの段落が最大幅を超えて長くなる場合にどうなるか確かめる文章です。", count: 3)

    @Test("Viewport units turn with the axes in vertical text")
    func viewportUnitsInVerticalText() async throws {
        let tall = fills(try await layout("<div class='t'>縦</div>", css: ".t{height:50vh}", vertical: true))
        #expect(tall.count == 1 && close(tall[0].height, 388), "\(tall)")
        for css in [".t{width:50vw}", ".t{min-width:50vw}"] {
            let wide = fills(try await layout("<div class='t'>縦</div>", css: css, vertical: true))
            #expect(wide.count == 1 && close(wide[0].width, 183) && close(wide[0].maxX, 366), "\(css): \(wide)")
        }
        // 5vw of margin across the page, between the two blocks.
        let margin = fills(try await layout("<div class='t'>縦</div><div class='n'>縦</div>",
                                            css: ".t{margin-left:5vw}", vertical: true))
        #expect(margin.count == 2 && close(margin[0].minX - margin[1].maxX, 18.3), "\(margin)")
    }

    @Test("A max-width holds a vertical block; its text runs on past it")
    func maxWidthInVerticalText() async throws {
        let held = fills(try await layout("<div class='t'>\(Self.long)</div><div class='n'>縦</div>",
                                          css: ".t{max-width:10vw}", vertical: true))
        #expect(held.count == 2 && close(held[0].width, 36.6), "\(held)")
        #expect(close(held[1].maxX, held[0].minX), "the next block starts at the limit: \(held)")
        // A value it cannot read leaves the earlier one.
        let kept = fills(try await layout("<div class='t'>\(Self.long)</div>",
                                          css: ".t{max-width:40px} .t{max-width:bogus}", vertical: true))
        #expect(kept.count == 1 && close(kept[0].width, 40), "\(kept)")
    }

    @Test("A picture's percentage across the page: of a block of a definite width, else none")
    func picturePercentagesInVerticalText() async throws {
        func picture(_ body: String, size: CGSize = CGSize(width: 400, height: 300)) async throws -> CGRect {
            let pages = try await layout(body, css: "", vertical: true, picture: size)
            return try #require(BrowserLayoutTestSupport.allImageFragments(pages).first).rect.rawValue
        }
        let limited = try await picture("<div style='width:200px'><img src='p.png' style='max-width:100%'/></div>")
        #expect(close(limited.width, 200) && close(limited.height, 150), "\(limited)")
        let half = try await picture("<div style='width:200px'><img src='p.png' style='width:50%'/></div>")
        #expect(close(half.width, 100) && close(half.height, 75), "\(half)")
        // In a paragraph, whose width is auto: the picture's own size (one that fits the
        // page, which the reader fits a wider one to).
        let small = CGSize(width: 200, height: 150)
        for style in ["max-width:50%", "width:50%", "width:calc(50% - 10px)"] {
            let own = try await picture("<p>甲<img src='p.png' style='\(style)'/>乙</p>", size: small)
            #expect(close(own.width, 200) && close(own.height, 150), "\(style): \(own)")
        }
        let viewportWide = try await picture("<p>甲<img src='p.png' style='width:50vw'/>乙</p>", size: small)
        #expect(close(viewportWide.width, 183) && close(viewportWide.height, 137.25), "\(viewportWide)")
        let viewportTall = try await picture("<p>甲<img src='p.png' style='width:40vh'/>乙</p>", size: small)
        #expect(close(viewportTall.width, 310.4) && close(viewportTall.height, 232.8), "\(viewportTall)")
    }

    /// A box held shorter than its text, on a page 300 tall: the text runs on over
    /// several pages, and the paragraph after the box starts at the box's end, under it.
    @Test("What follows a box held shorter than its text stays in sight", arguments: [
        ("div{height:40px}", false), ("div{max-height:40px}", false), ("div{max-width:40px}", true),
        // A filled or bordered paragraph inside ends where the held text does.
        ("div{max-height:40px} div p{background-color:#eee}", false),
        ("div{max-height:40px} div p{border:1px solid #000}", false)])
    func whatFollowsAHeldBoxStaysInSight(_ css: String, _ vertical: Bool) async throws {
        let text = String(repeating: "滿紙荒唐言一把辛酸淚都云作者痴誰解其中味", count: 120)
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 300, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = vertical ? .verticalRTL : .horizontal
        let doc = BrowserLayoutDocument(html: "<html><body><div><p>\(text)</p></div><p>後段落</p></body></html>",
                                        cssTexts: ["body{margin:0} p{margin:0} " + css], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 300))
        #expect(pages.count > 3, "\(css): \(pages.count) pages")
        let target = (doc.lastSourceText as NSString).range(of: "後段落").location
        let after = pages.compactMap { page in
            BrowserLayoutTestSupport.allTextFragments([page]).first { NSLocationInRange(target, $0.sourceRange) }
                .map { (page.index, $0.rect.rawValue) }
        }
        #expect(after.count == 1 && after[0].0 == 0, "\(css): \(after)")
        if !vertical, let rect = after.first?.1 { #expect(close(rect.minY, 40), "\(css): \(rect)") }
        let bounds = CGRect(x: 0, y: 0, width: 366, height: 300).insetBy(dx: -0.5, dy: -0.5)
        for page in pages {
            for fragment in BrowserLayoutTestSupport.allTextFragments([page]) {
                #expect(bounds.contains(fragment.rect.rawValue), "\(css): page \(page.index) \(fragment.rect.rawValue)")
            }
        }
        // Every character is on a page: the paragraph after on the first, under the held text.
        let shown = BrowserLayoutTestSupport.visibleText(pages, sourceText: doc.lastSourceText)
        #expect(shown.count == text.count + 3 && shown.hasSuffix("味"), "\(css): \(shown.count) of \(text.count + 3)")
    }

    /// A flex line taller than a page after a box held shorter than its text: the line's
    /// items, side by side, are gathered whole with the held text.
    @Test("A flex line after a held box keeps its items side by side")
    func aFlexLineAfterAHeldBox() async throws {
        let short = String(repeating: "滿紙荒唐言", count: 8)
        let long = String(repeating: "一把辛酸淚都云作者痴誰解其中味", count: 40)
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 300, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .horizontal
        let html = "<html><body><div class='h'><p>\(short)</p></div><div class='f'><p>甲\(long)</p><p>乙\(long)</p></div><p>後段落</p></body></html>"
        let css = "body{margin:0} p{margin:0} .h{max-height:20px} .f{display:flex} .f p{flex:1}"
        #expect(BrowserLayoutCapabilityScanner.scan(html: html, cssTexts: [css], writingMode: .horizontal).supported)
        let doc = BrowserLayoutDocument(html: html, cssTexts: [css], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 300))
        let source = doc.lastSourceText as NSString
        for mark in ["甲", "乙"] {
            let at = source.range(of: mark).location
            let page = pages.first { BrowserLayoutTestSupport.allTextFragments([$0]).contains { NSLocationInRange(at, $0.sourceRange) } }
            #expect(page?.index == 0, "\(mark) on page \(String(describing: page?.index))")
        }
        let bounds = CGRect(x: 0, y: 0, width: 366, height: 300).insetBy(dx: -0.5, dy: -0.5)
        for page in pages {
            for fragment in BrowserLayoutTestSupport.allTextFragments([page]) {
                #expect(bounds.contains(fragment.rect.rawValue), "page \(page.index) \(fragment.rect.rawValue)")
            }
        }
        let shown = BrowserLayoutTestSupport.visibleText(pages, sourceText: doc.lastSourceText)
        #expect(shown.count == short.count + 2 * (long.count + 1) + 3, "\(shown.count)")
    }

    /// A reading position in the held text: laying out pages lazily up to it stops at the
    /// page holding it, not at the first page, which also holds the paragraph after.
    @Test("Laying out up to a position in held text reaches its page")
    func layingOutUpToHeldText() async throws {
        let text = String(repeating: "滿紙荒唐言一把辛酸淚都云作者痴誰解其中味", count: 120)
        let html = "<html><body><div><p>\(text)</p></div><p>後段落</p></body></html>"
        let css = ["body{margin:0} p{margin:0} div{height:40px}"]
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 300, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        let session = BrowserLayoutSession(html: html, cssTexts: css, config: config,
                                           imageLoader: { _ in nil }, generation: 0)
        let target = 1_500
        try await session.layout(untilSourceOffset: target)
        let holding = session.completedPages.contains { page in
            BrowserLayoutTestSupport.allTextFragments([page]).contains { NSLocationInRange(target, $0.sourceRange) }
        }
        #expect(holding, "\(session.pageCountSoFar()) pages laid out")
    }

    /// The document's extent takes in text that runs past the last box: across a vertical
    /// chapter, document positions are measured from its end.
    @Test("Text past the last box keeps its place in the document")
    func textPastTheLastBoxKeepsItsPlace() async throws {
        let text = String(repeating: "滿紙荒唐言一把辛酸淚都云作者痴誰解其中味", count: 120)
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 300, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let doc = BrowserLayoutDocument(html: "<html><body><p>前</p><div><p>\(text)</p></div></body></html>",
                                        cssTexts: ["body{margin:0} p{margin:0} div{max-width:40px}"], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 300))
        let lowest = BrowserLayoutTestSupport.allTextFragments(pages).map(\.documentRect.rawValue.minX).min() ?? -1
        #expect(lowest > -0.5, "\(lowest)")
    }

    /// `width: 50vw` on a 100 by 100 picture in an inline-block, on a page 366 wide: the
    /// box is as long as the picture, 183, rather than its intrinsic 100.
    @Test("A picture sized by the viewport sizes its inline-block in vertical text")
    func pictureInAnInlineBlockInVerticalText() async throws {
        let pages = try await layout("<p>縦<span style='display:inline-block'><img src='a.png' style='width:50vw'/></span>縦</p>",
                                     css: "", vertical: true, picture: CGSize(width: 100, height: 100))
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(pages).first)
        #expect(close(picture.rect.rawValue.width, 183) && close(picture.rect.rawValue.height, 183),
                "\(picture.rect.rawValue)")
    }

    @Test("A limit on the body keeps the whole chapter")
    func aLimitOnTheBodyKeepsTheChapter() async throws {
        let text = String(repeating: "滿紙荒唐言一把辛酸淚都云作者痴誰解其中味", count: 40) + "終"
        for (css, vertical) in [("body{max-height:50px}", false), ("body{max-width:40px}", true)] {
            var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 776, rootFontSize: 17,
                                             fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
            config.writingMode = vertical ? .verticalRTL : .horizontal
            let doc = BrowserLayoutDocument(html: "<html><body><p>\(text)</p></body></html>",
                                            cssTexts: ["body{margin:0} " + css], config: config)
            let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 776))
            let shown = BrowserLayoutTestSupport.visibleText(pages, sourceText: doc.lastSourceText)
            #expect(shown.hasSuffix("終") && pages.count > 1, "\(css): \(pages.count) pages, ends \(shown.suffix(3))")
        }
    }

    @Test("Horizontal: viewport units across the line, max-height, and limits lifted or kept")
    func horizontalLimits() async throws {
        let wide = fills(try await layout("<div class='t'>横</div>", css: ".t{width:50vw}", vertical: false))
        #expect(wide.count == 1 && close(wide[0].width, 183), "\(wide)")
        let margin = fills(try await layout("<div class='t'>横</div>", css: ".t{margin-left:10vw}", vertical: false))
        #expect(margin.count == 1 && close(margin[0].minX, 36.6) && close(margin[0].width, 329.4), "\(margin)")
        let held = fills(try await layout("<div class='t'>\(Self.long)</div><div class='n'>横</div>",
                                          css: ".t{max-height:3em}", vertical: false))
        #expect(held.count == 2 && close(held[0].height, 51) && close(held[1].minY, held[0].maxY), "\(held)")
        let viewport = fills(try await layout("<div class='t'>\(Self.long)</div>", css: ".t{max-height:10vh}", vertical: false))
        #expect(viewport.count == 1 && close(viewport[0].height, 77.6), "\(viewport)")
        let percentage = fills(try await layout("<div class='t'>\(Self.long)</div>", css: ".t{max-height:50%}", vertical: false))
        #expect(percentage.count == 1 && percentage[0].height > 100, "a percentage limit is none: \(percentage)")
        let lifted = fills(try await layout("<div class='t'>横</div>", css: ".t{max-width:100px} .t{max-width:none}", vertical: false))
        #expect(lifted.count == 1 && close(lifted[0].width, 366), "\(lifted)")
        let keptMax = fills(try await layout("<div class='t'>\(Self.long)</div>", css: ".t{max-height:20px} .t{max-height:bogus}", vertical: false))
        #expect(keptMax.count == 1 && close(keptMax[0].height, 20), "\(keptMax)")
        let keptMin = fills(try await layout("<div class='t'>横</div>", css: ".t{min-height:100px} .t{min-height:bogus}", vertical: false))
        #expect(keptMin.count == 1 && close(keptMin[0].height, 100), "\(keptMin)")
    }
}
