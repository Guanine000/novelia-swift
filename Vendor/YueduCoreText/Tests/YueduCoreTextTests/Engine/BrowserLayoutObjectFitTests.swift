import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// A picture's percentage height against a parent of definite height, a specified
/// height kept when the width is clamped (CSS 2.1 §10.4), and `object-fit` painting
/// the picture inside its box (CSS Images 3 §5.5), as WebKit lays them out.
@MainActor
struct BrowserLayoutObjectFitTests {
    /// 240 × 160, and 120 × 200.
    private static let wide = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 240, height: 160), color: .gray)
    private static let tall = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 120, height: 200), color: .gray)
    /// A cover of the ratio a publisher's covers have.
    private static let cover = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 1000, height: 1556), color: .gray)

    private static func image(_ name: String) -> UIImage? {
        switch name {
        case "tall.png": return tall
        case "cover.png": return cover
        default: return wide
        }
    }

    private static func pictures(_ html: String, css: String, width: CGFloat = 366, height: CGFloat = 800)
        async throws -> [ImageFragment] {
        let (pages, _) = try await BrowserLayoutTestSupport.layout(
            "<html><body>\(html)</body></html>", cssTexts: ["body { margin: 8px }", css],
            width: width, height: height, imageLoader: { Self.image($0) })
        return BrowserLayoutTestSupport.allImageFragments(pages)
    }

    private static func expectRect(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(rect.minX - x) < 0.5 && abs(rect.minY - y) < 0.5
                && abs(rect.width - w) < 0.5 && abs(rect.height - h) < 0.5,
                "\(rect) is not (\(x), \(y), \(w), \(h))", sourceLocation: sourceLocation)
    }

    static let coverCSS = """
        img { max-height: 100%; max-width: 100%; margin: 0; padding: 0; object-fit: contain }
        img.fill_height { height: 100% }
        .height_100 { text-align: center; height: 100%; height: 98vh; max-height: 100%; max-width: 100%; clear: both }
        """

    @Test("a cover's box takes the parent's 98vh, and the picture is painted whole inside it")
    func coverPageBox() async throws {
        let pictures = try await Self.pictures(
            "<div class='height_100'><img class='fill_height' src='cover.png'/></div>", css: Self.coverCSS)
        let picture = try #require(pictures.first)
        // height: 100% of 98vh = 784; the width from the ratio (504) is clamped to the
        // 350 the body leaves, and the specified height stays.
        Self.expectRect(picture.rect.rawValue, 8, 8, 350, 784)
        let tiling = try #require(picture.tiling)
        let painted = 350 * 1556.0 / 1000
        Self.expectRect(tiling.tile, 8, 8 + (784 - painted) / 2, 350, painted)
        Self.expectRect(tiling.clip, 8, 8, 350, 784)
        #expect(!tiling.repeatsX && !tiling.repeatsY)
    }

    @Test("scroll mode paints the cover the same way")
    func coverPageInScrollMode() throws {
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        let document = BrowserLayoutDocument(
            html: "<html><body><div class='height_100'><img class='fill_height' src='cover.png'/></div></body></html>",
            cssTexts: ["body { margin: 8px }", Self.coverCSS], config: config, imageLoader: { Self.image($0) })
        let result = try document.makeLayout(containerSize: CGSize(width: 366, height: 800))
        let scroll = BrowserScrollDocument.make(pipeline: result, contentWidth: 366, contentInsets: .zero)
        let picture = try #require(scroll.displayList.items.compactMap { item -> DisplayImageItem? in
            if case .image(let image) = item, !image.isBackgroundPaint { return image }
            return nil
        }.first)
        Self.expectRect(picture.rect.rawValue, 8, 8, 350, 784)
        let tiling = try #require(picture.tiling)
        Self.expectRect(tiling.tile, 8, 8 + (784 - 350 * 1556.0 / 1000) / 2, 350, 350 * 1556.0 / 1000)
    }

    @Test("the scroll reader's viewport session paints the cover the same way")
    func coverPageInViewportSession() throws {
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        let document = HTMLLayoutDocument(
            input: .currentCompatibility(
                html: "<html><body><div class='height_100'><img class='fill_height' src='cover.png'/></div></body></html>",
                cssTexts: ["body { margin: 8px }", Self.coverCSS]),
            configuration: config, imageLoader: { Self.image($0) })
        let scroll = try document.makeViewportSession().layout(in: CGRect(x: 0, y: 0, width: 366, height: 100_000))
        let picture = try #require(scroll.displayList.items.compactMap { item -> DisplayImageItem? in
            if case .image(let image) = item, !image.isBackgroundPaint { return image }
            return nil
        }.first)
        Self.expectRect(picture.rect.rawValue, 8, 8, 350, 784)
        let tiling = try #require(picture.tiling)
        Self.expectRect(tiling.tile, 8, 8 + (784 - 350 * 1556.0 / 1000) / 2, 350, 350 * 1556.0 / 1000)
    }

    @Test("a viewport session's first window inside the cover still draws it", arguments: [
        CGRect(x: 0, y: 300, width: 366, height: 300), CGRect(x: 0, y: 450, width: 366, height: 1200),
    ])
    func coverFirstWindowInsideIt(window: CGRect) throws {
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        let text = (0..<40).map { "<p>Paragraph \($0) of the first chapter after its cover.</p>" }.joined()
        let document = HTMLLayoutDocument(
            input: .currentCompatibility(
                html: "<html><body><div class='height_100'><img class='fill_height' src='cover.png'/></div>\(text)</body></html>",
                cssTexts: ["body { margin: 8px }", Self.coverCSS]),
            configuration: config, imageLoader: { Self.image($0) })
        let scroll = try document.makeViewportSession().layout(in: window)
        let picture = scroll.displayList.items.compactMap { item -> DisplayImageItem? in
            if case .image(let image) = item, !image.isBackgroundPaint { return image }
            return nil
        }.first
        #expect(picture.map { abs($0.rect.rawValue.height - 784) < 0.5 } == true, "\(window)")
    }

    @Test("a scroll estimate counts pictures side by side once, and only those not measured yet")
    func unmeasuredPictureEstimate() throws {
        let style = ComputedStyle()
        let image = try #require(Self.image("cover.png"))
        func picture(_ at: Int, _ width: CGFloat = 75, _ height: CGFloat = 300) -> InlineRun {
            InlineRun(text: "\u{FFFC}", style: style, sourceRange: NSRange(location: at, length: 1),
                      atomic: AtomicInline(source: "cover.png", image: image, usedSize: CGSize(width: width, height: height)))
        }
        let row = [picture(0), picture(1), picture(2), picture(3)]
        // Four 75-point pictures share a 350-point line: one line 300 tall.
        #expect(BrowserViewportLayoutState.pictureExtent(of: row, from: 0, lineHeight: 20, lineWidth: 350) == 280)
        // A fifth does not fit, and starts a second line.
        #expect(BrowserViewportLayoutState.pictureExtent(of: row + [picture(4)], from: 0, lineHeight: 20,
                                                         lineWidth: 350) == 560)
        // A forced break ends a line, however much room it has left.
        let broken = [picture(0), InlineRun(text: "\n", style: style, sourceRange: NSRange(location: 1, length: 1),
                                            isHardBreak: true), picture(2)]
        #expect(BrowserViewportLayoutState.pictureExtent(of: broken, from: 0, lineHeight: 20, lineWidth: 350) == 560)
        // Pictures before the measured lines' end are measured already.
        #expect(BrowserViewportLayoutState.pictureExtent(of: broken, from: 2, lineHeight: 20, lineWidth: 350) == 280)
        // A picture no taller than a line adds nothing.
        #expect(BrowserViewportLayoutState.pictureExtent(of: [picture(0, 10, 12)], from: 0, lineHeight: 20,
                                                         lineWidth: 350) == 0)
        // A ruby whose base is a picture counts it, a picture in its reading over it.
        let atom = AtomicInline(source: "cover.png", image: image, usedSize: CGSize(width: 75, height: 300))
        let reading = AtomicInline(source: "cover.png", image: image, usedSize: CGSize(width: 10, height: 10))
        var gloss = RubyAnnotationPiece(text: "\u{FFFC}", style: style, nodeID: 0, linkTarget: nil)
        gloss.atomic = reading
        let ruby = RubyInlineUnit(
            base: [RubyInlinePiece(text: "\u{FFFC}", style: style, sourceRange: NSRange(location: 0, length: 1),
                                   nodeID: 0, linkTarget: nil, atomic: atom)],
            annotation: RubyAnnotation(pieces: [gloss]), sourceRange: NSRange(location: 0, length: 1),
            nodeID: 0, linkTarget: nil, alignment: .center, position: .over)
        let rubyRun = InlineRun(text: "\u{FFFC}", style: style, sourceRange: NSRange(location: 0, length: 1),
                                nodeID: 0, linkTarget: nil, ruby: ruby)
        #expect(BrowserViewportLayoutState.pictureExtent(of: [rubyRun], from: 0, lineHeight: 20, lineWidth: 350) == 290)
    }

    @Test("each object-fit value places the picture in a 200 × 100 box", arguments: [
        // value, picture, painted rect relative to the box (nil: the box itself)
        ("fill", "wide.png", nil as CGRect?),
        ("contain", "wide.png", CGRect(x: 25, y: 0, width: 150, height: 100)),
        ("cover", "wide.png", CGRect(x: 0, y: -50.0 / 3, width: 200, height: 400.0 / 3)),
        ("none", "wide.png", CGRect(x: -20, y: -30, width: 240, height: 160)),
        ("scale-down", "wide.png", CGRect(x: 25, y: 0, width: 150, height: 100)),
        ("contain", "tall.png", CGRect(x: 70, y: 0, width: 60, height: 100)),
        ("none", "tall.png", CGRect(x: 40, y: -50, width: 120, height: 200)),
        ("scale-down", "tall.png", CGRect(x: 70, y: 0, width: 60, height: 100)),
    ])
    func objectFitValues(_ value: String, _ source: String, _ painted: CGRect?) async throws {
        let pictures = try await Self.pictures(
            "<p><img src='\(source)'/></p>",
            css: "p { margin: 0 } img { width: 200px; height: 100px; object-fit: \(value) }")
        let picture = try #require(pictures.first)
        let box = picture.rect.rawValue
        #expect(abs(box.width - 200) < 0.5 && abs(box.height - 100) < 0.5)
        guard let painted else {
            #expect(picture.tiling == nil)
            return
        }
        let tiling = try #require(picture.tiling)
        Self.expectRect(tiling.tile, box.minX + painted.minX, box.minY + painted.minY, painted.width, painted.height)
        #expect(tiling.clip == box)
    }

    @Test("a picture smaller than its box under scale-down keeps its own size")
    func scaleDownKeepsSmallPicture() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>",
            css: "p { margin: 0 } img { width: 300px; height: 200px; object-fit: scale-down }")
        let picture = try #require(pictures.first)
        let tiling = try #require(picture.tiling)
        let box = picture.rect.rawValue
        Self.expectRect(tiling.tile, box.minX + 30, box.minY + 20, 240, 160)
    }

    @Test("a specified height stays when max-width clamps the width, and fill stretches the picture")
    func specifiedHeightStaysUnderMaxWidth() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>", css: "p { margin: 0 } img { height: 120px; max-width: 100px }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.width - 100) < 0.5 && abs(picture.rect.height - 120) < 0.5)
        #expect(picture.tiling == nil)
    }

    @Test("a height from an HTML attribute scales with a clamped width, as the reader's img { height: auto } has it")
    func attributeHeightScalesWithClampedWidth() async throws {
        let pictures = try await Self.pictures(
            "<p><img width='480' height='320' src='wide.png'/></p>", css: "p { margin: 0 } img { max-width: 100% }",
            width: 300, height: 400)
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.width - 284) < 0.5 && abs(picture.rect.height - 284 / 1.5) < 0.5)
    }

    @Test("a height from CSS stays when the picture is clamped to the container's width")
    func authoredHeightStaysAtContainerWidth() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>", css: "p { margin: 0 } img { height: 300px }", width: 300, height: 400)
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.width - 284) < 0.5 && abs(picture.rect.height - 300) < 0.5)
        #expect(picture.tiling == nil)
    }

    @Test("a vertical chapter's pictures fill their boxes and keep their proportions")
    func verticalChapterIgnoresObjectFit() async throws {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 400, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        config.writingMode = .verticalRTL
        let document = BrowserLayoutDocument(
            html: "<html><body><p><img src='wide.png'/></p></body></html>",
            cssTexts: ["img { width: 200px; height: 100px; object-fit: contain }"],
            config: config, imageLoader: { Self.image($0) })
        let pages = try await document.renderPages(containerSize: CGSize(width: 300, height: 400))
        let pictures = BrowserLayoutTestSupport.allImageFragments(pages)
        #expect(!pictures.isEmpty)
        #expect(pictures.allSatisfy { $0.tiling == nil })
    }

    @Test("a specified width stays when max-height clamps the height")
    func specifiedWidthStaysUnderMaxHeight() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>", css: "p { margin: 0 } img { width: 200px; max-height: 50px }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.width - 200) < 0.5 && abs(picture.rect.height - 50) < 0.5)
    }

    @Test("a picture's percentage height resolves against a parent whose height is a length", arguments: [
        ("display: block; height: 50%", 75.0),
        ("height: 50%", 75.0),
        ("max-height: 50%", 75.0),
    ])
    func percentageHeightInDefiniteParent(_ style: String, _ height: CGFloat) async throws {
        let pictures = try await Self.pictures(
            "<div><img src='wide.png'/></div>", css: "div { height: 150px } img { \(style) }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.height - height) < 0.5)
        #expect(abs(picture.rect.width - height * 1.5) < 0.5)
    }

    @Test("a picture's percentage height in a parent of auto or percentage height stays auto", arguments: [
        "div { }", "div { height: 50% }",
    ])
    func percentageHeightInIndefiniteParent(_ parent: String) async throws {
        let pictures = try await Self.pictures(
            "<div><img src='wide.png'/></div>", css: parent + " img { height: 50%; max-height: 10% }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.width - 240) < 0.5 && abs(picture.rect.height - 160) < 0.5)
    }

    @Test("a kept height's maximum applies before the width's, and the width follows it")
    func keptHeightClampsFirst() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>",
            css: "p { margin: 0 } img { height: 300px; max-width: 400px; max-height: 150px }")
        let picture = try #require(pictures.first)
        // 150 tall, and 225 wide from the ratio, under the 350 the body leaves and the 400.
        #expect(abs(picture.rect.height - 150) < 0.5 && abs(picture.rect.width - 225) < 0.5)
        let clamped = try #require(try await Self.pictures(
            "<p><img src='wide.png'/></p>",
            css: "p { margin: 0 } img { height: 300px; max-width: 200px; max-height: 150px }").first)
        #expect(abs(clamped.rect.height - 150) < 0.5 && abs(clamped.rect.width - 200) < 0.5)
    }

    @Test("the container's width clamps a kept width before max-height, and the height follows it")
    func containerWidthClampsBeforeMaxHeight() async throws {
        let pictures = try await Self.pictures(
            "<p><img src='wide.png'/></p>", css: "p { margin: 0 } img { width: 600px; max-height: 250px }")
        let picture = try #require(pictures.first)
        // 600 wide is clamped to the 350 the body leaves; the height from the ratio, 233.3, is
        // under 250.
        #expect(abs(picture.rect.width - 350) < 0.5 && abs(picture.rect.height - 350 / 1.5) < 0.5)
    }

    @Test("a block picture's box is as tall as the picture its percentage maximum leaves")
    func blockPictureBoxFollowsClamp() async throws {
        let (pages, _) = try await BrowserLayoutTestSupport.layout(
            "<html><body><div><img src='wide.png'/></div><p>after</p></body></html>",
            cssTexts: ["body { margin: 0 } p { margin: 0 }",
                       "div { height: 200px } img { display: block; height: 180px; max-height: 50% }"],
            width: 366, height: 800, imageLoader: { Self.image($0) })
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(pages).first)
        #expect(abs(picture.rect.height - 100) < 0.5)
        let text = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first { $0.rect.rawValue.width > 0.5 })
        #expect(abs(text.rect.rawValue.minY - 200) < 1)
    }

    @Test("an inline picture's percentage height passes over the anonymous block text beside it makes")
    func percentageHeightPastAnonymousBlock() async throws {
        let pictures = try await Self.pictures(
            "<div><img src='wide.png'/><p>after</p></div>", css: "div { height: 150px } img { height: 50% }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.height - 75) < 0.5)
    }

    @Test("a huge percentage height is clamped like any length, and scroll mode paints it")
    func hugePercentageHeightIsClamped() throws {
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 800, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        let document = BrowserLayoutDocument(
            html: "<html><body><div style='height:100px'><img style='display:block;width:100px;height:1e24%' src='wide.png'/></div></body></html>",
            cssTexts: ["body { margin: 0 }"], config: config, imageLoader: { Self.image($0) })
        let result = try document.makeLayout(containerSize: CGSize(width: 366, height: 800))
        let scroll = BrowserScrollDocument.make(pipeline: result, contentWidth: 366, contentInsets: .zero)
        let picture = try #require(scroll.displayList.items.compactMap { item -> DisplayImageItem? in
            if case .image(let image) = item, !image.isBackgroundPaint { return image }
            return nil
        }.first)
        #expect(picture.rect.rawValue.height == CSSLengthResolver.maximumLength)
    }

    @Test("a border-box parent's padding is not part of the height a picture resolves against")
    func borderBoxParent() async throws {
        let pictures = try await Self.pictures(
            "<div><img src='wide.png'/></div>",
            css: "div { box-sizing: border-box; height: 120px; padding: 10px 0 } img { height: 50% }")
        let picture = try #require(pictures.first)
        #expect(abs(picture.rect.height - 50) < 0.5)
    }

    @Test("a page fit clamps only the height of a box whose picture is fitted inside it")
    func pageFitKeepsWidthOfFittedBox() async throws {
        let pictures = try await Self.pictures(
            "<div><img src='wide.png'/></div>",
            css: "div { height: 600px } img { height: 100%; max-width: 100%; object-fit: contain }",
            width: 300, height: 400)
        let picture = try #require(pictures.first)
        // 284 wide (the body's width), and the page's 400 tall less nothing: the box is
        // the page's height, and the picture is painted whole inside it.
        #expect(abs(picture.rect.width - 284) < 0.5)
        #expect(picture.rect.height <= 400 + 0.5 && picture.rect.height > 380)
        let tiling = try #require(picture.tiling)
        #expect(abs(tiling.tile.width - 284) < 0.5 && abs(tiling.tile.height - 284 / 1.5) < 0.5)
    }
}
