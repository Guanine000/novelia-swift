import Testing
import UIKit
@testable import YueduCoreText

/// An element's own `background-image` is painted with its box: over its
/// background colour, under its border, positioned in its padding box and
/// clipped to its border box (CSS Backgrounds 3 §3). Only the page's (html/body)
/// used to be drawn; every other element's image was dropped.
@MainActor
struct BoxBackgroundTests {

    private static let loader: @Sendable (String) -> UIImage? = { source in
        source == "a.png" ? BrowserLayoutTestSupport.makeImage(size: CGSize(width: 40, height: 20), color: .red) : nil
    }

    /// The fills of `pages` that carry a background image, as the display list draws them.
    private static func paintedBackgrounds(_ pages: [PageFragments]) -> [DisplayFillItem] {
        pages.flatMap { page in
            DisplayListBuilder.build(for: page).items.compactMap { item -> DisplayFillItem? in
                guard case .fill(let fill) = item, fill.backgroundImage != nil else { return nil }
                return fill
            }
        }
    }

    @Test func blockImageIsPlacedInThePaddingBoxAndClippedToTheBorderBox() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: ["body { margin: 0 } .b { background: #eee url(a.png) no-repeat right bottom; border: 5px solid black; padding: 10px }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        let box = fill.rect.rawValue
        #expect(tiling.clip == box)
        #expect(!tiling.repeatsX && !tiling.repeatsY)
        #expect(tiling.tile.size == CGSize(width: 40, height: 20))
        // `right bottom` puts the image's far corner on the padding box's, inside the border.
        #expect(abs(tiling.tile.maxX - (box.maxX - 5)) < 0.01)
        #expect(abs(tiling.tile.maxY - (box.maxY - 5)) < 0.01)
        #expect(fill.color != .clear)
        #expect(fill.hasVisibleBorder)
    }

    @Test func boxWithOnlyAnImageGetsAFill() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>before</p><hr class="t"/><p>after</p></body></html>"#,
            cssTexts: ["hr.t { background: url(a.png) no-repeat center; height: 1em; border: none; margin: 0.5em 0 }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        #expect(fill.color == .clear)
        #expect(abs(tiling.tile.midX - fill.rect.rawValue.midX) < 0.01)
        #expect(abs(tiling.tile.midY - fill.rect.rawValue.midY) < 0.01)
    }

    @Test func percentagesAndRepeatsFollowTheBox() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: ["body { margin: 0 } .b { background-image: url(a.png); background-repeat: repeat-x; background-size: 25% auto; height: 100px }"],
            imageLoader: Self.loader)
        let fill = try #require(Self.paintedBackgrounds(layout.pages).first)
        let tiling = try #require(fill.backgroundTiling)
        #expect(abs(tiling.tile.width - fill.rect.rawValue.width / 4) < 0.01)
        #expect(tiling.repeatsX && !tiling.repeatsY)
        #expect(tiling.tiles().count == 4)
    }

    @Test func inlineElementPaintsItsImage() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>a <span class="m">marked</span> b</p></body></html>"#,
            cssTexts: [".m { background: url(a.png) }"], imageLoader: Self.loader)
        #expect(!Self.paintedBackgrounds(layout.pages).isEmpty)
    }

    @Test func missingImageDrawsTheColourAlone() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#,
            cssTexts: [".b { background: #eee url(missing.png) }"], imageLoader: Self.loader)
        #expect(Self.paintedBackgrounds(layout.pages).isEmpty)
        let fills = layout.pages.flatMap { DisplayListBuilder.build(for: $0).items }.compactMap { item -> DisplayFillItem? in
            if case .fill(let fill) = item, fill.color != .clear { return fill }
            return nil
        }
        #expect(!fills.isEmpty)
    }

    @Test func pageBackgroundStaysThePagesOwn() async throws {
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><p>text</p></body></html>"#,
            cssTexts: ["body { background: url(a.png) }"], imageLoader: Self.loader)
        #expect(Self.paintedBackgrounds(layout.pages).isEmpty)
        #expect(BrowserLayoutTestSupport.allImageFragments(layout.pages).contains { $0.isBackgroundPaint })
    }

    @Test func scrollDocumentPaintsTheImage() throws {
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let input = HTMLLayoutDocument(input: .currentCompatibility(
                                           html: #"<html><body><div class="b">text</div></body></html>"#,
                                           cssTexts: [".b { background: url(a.png) no-repeat; padding: 20px }"]),
                                       configuration: config, imageLoader: Self.loader)
        let document = try input.prepareContinuous(validateCapabilities: false).makeDocument()
        let painted = document.displayList.items.contains { item in
            if case .fill(let fill) = item { return fill.backgroundImage != nil && fill.backgroundTiling != nil }
            return false
        }
        #expect(painted)
    }

    /// A box a page break slices keeps one background, cut at the break: an image
    /// at its top shows on its first page only, and tiles run on across the break.
    @Test func slicedBoxKeepsOneBackground() async throws {
        let css = "body { margin: 0 } .b { background: url(a.png) no-repeat left top; height: 300px } "
            + ".r { background: url(a.png) repeat-y; height: 310px }"
        let single = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="b">text</div></body></html>"#, cssTexts: [css], height: 200,
            imageLoader: Self.loader)
        let fills = Self.paintedBackgrounds(single.pages)
        try #require(fills.count == 2)
        #expect(fills[0].backgroundTiling?.tiles().count == 1)
        #expect(fills[1].backgroundTiling?.tiles().isEmpty == true)

        let tiled = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="r">text</div></body></html>"#, cssTexts: [css], height: 200,
            imageLoader: Self.loader)
        let slices = Self.paintedBackgrounds(tiled.pages)
        try #require(slices.count == 2)
        let first = try #require(slices[0].backgroundTiling), second = try #require(slices[1].backgroundTiling)
        // The second page's tiles continue the first page's: 200pt of a 20pt tile is ten whole tiles.
        #expect(abs((second.tile.minY - slices[1].rect.rawValue.minY) - (first.tile.minY - slices[0].rect.rawValue.minY - 200)) < 0.01)
        #expect(second.tiles().first.map { abs($0.minY - slices[1].rect.rawValue.minY) < 0.01 } == true)
    }

    /// A continuous chapter has no screen to fix a `fixed` layer to when it is laid out:
    /// it is placed against its own box, as `scroll` places it.
    @Test func continuousFixedLayerIsPlacedAgainstItsBox() throws {
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let input = HTMLLayoutDocument(input: .currentCompatibility(
                                           html: #"<html><body><div class="b">text</div></body></html>"#,
                                           cssTexts: [".b { background: url(a.png) no-repeat center fixed; padding: 40px }"]),
                                       configuration: config, imageLoader: Self.loader)
        let document = try input.prepareContinuous(validateCapabilities: false).makeDocument()
        let fill = try #require(document.displayList.items.compactMap { item -> DisplayFillItem? in
            if case .fill(let fill) = item, fill.backgroundTiling != nil { return fill }
            return nil
        }.first)
        let tile = try #require(fill.backgroundTiling?.tile)
        #expect(abs(tile.midY - fill.rect.rawValue.midY) < 0.01)
        #expect(abs(tile.midX - fill.rect.rawValue.midX) < 0.01)
    }

    @Test func evaluationListsTheSourcesOfDisplayedElements() throws {
        let html = #"<html><body style="background: url(page.png)"><p class="a">x</p><p class="h">y</p><p class="a">z</p></body></html>"#
        let css = ".a { background: url(a.png) } .h { display: none; background: url(hidden.png) }"
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let evaluation = try BrowserChapterDocument(input: .currentCompatibility(html: html, cssTexts: [css]))
            .evaluate(configuration: config)
        #expect(evaluation.backgroundImageSources == ["page.png", "a.png"])
    }

    /// The tree starts at `body`; the page draws `html`'s image before `body`'s.
    @Test func evaluationListsTheRootElementsSource() throws {
        let html = #"<html style="background: url(canvas.png)"><body style="background: url(body.png)"><p>x</p></body></html>"#
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 600, rootFontSize: 17)
        let evaluation = try BrowserChapterDocument(input: .currentCompatibility(html: html, cssTexts: []))
            .evaluate(configuration: config)
        #expect(evaluation.backgroundImageSources == ["canvas.png", "body.png"])
    }

    /// `background-size: 0.0001px` repeats more tiles than memory holds; the layer draws nothing.
    @Test func vanishinglySmallTilesDrawNothing() {
        let tiling = BackgroundTiling(tile: CGRect(x: 0, y: 0, width: 1e-8, height: 1e-8), repeatsX: true,
                                      repeatsY: true, clip: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(tiling.tiles().isEmpty)
        // A dense texture over a whole page is drawn, all twenty thousand tiles of it.
        let texture = BackgroundTiling(tile: CGRect(x: 0, y: 0, width: 4, height: 4), repeatsX: true,
                                       repeatsY: true, clip: CGRect(x: 0, y: 0, width: 390, height: 844))
        var count = 0
        texture.forEachTile { _ in count += 1 }
        #expect(count == 98 * 211)
        #expect(texture.tiles().count == count)
    }

    /// A length beyond WebKit's largest is clamped to it, as a browser clamps it.
    @Test func hugeLengthsAreClamped() {
        #expect(CSSLengthResolver.resolve(.px(1e24), emBase: 16, remBase: 16, percentBase: 0) == 33_554_431)
        #expect(CSSLengthResolver.resolve(.px(-1e24), emBase: 16, remBase: 16, percentBase: 0) == -33_554_431)
        #expect(CSSLengthResolver.resolve(.px(.nan), emBase: 16, remBase: 16, percentBase: 0) == nil)
    }

    /// The last slice of a box is positioned in the box as it ended: here the break
    /// discards 30pt of margin inside it, and its bottom image stays in view.
    @Test func lastSliceIsPositionedInTheBoxAsItEnded() async throws {
        let css = "body { margin: 0 } p { margin: 0 } .c { background: url(a.png) no-repeat left bottom }"
        let layout = try await BrowserLayoutTestSupport.layout(
            #"<html><body><div class="c"><p style="height: 170px; margin-bottom: 60px">a</p><p style="height: 30px">b</p></div></body></html>"#,
            cssTexts: [css], height: 200, imageLoader: Self.loader)
        let slices = Self.paintedBackgrounds(layout.pages)
        try #require(slices.count == 2)
        #expect(slices[0].backgroundTiling?.tiles().isEmpty == true)
        let last = try #require(slices[1].backgroundTiling)
        #expect(last.tiles().count == 1)
        #expect(abs(last.tile.maxY - slices[1].rect.rawValue.maxY) < 0.01)
    }
}
