import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// Formulas and vector pictures the host draws (`BrowserExternalEmbedKind`): admission
/// takes them only when the host says it can draw them, the evaluation lists what to
/// draw, and layout takes each as a picture that holds one U+FFFC whether or not the
/// host drew it.
@Suite @MainActor
struct ExternalEmbedTests {

    private static let css = "body { margin: 0; line-height: 1.5 } p { margin: 0 }"

    private static func config(_ embeds: Set<BrowserExternalEmbedKind>,
                               writingMode: ReaderWritingMode = .horizontal) -> BrowserLayoutConfig {
        var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 2000, rootFontSize: 17,
                                         fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.supportedExternalEmbeds = embeds
        config.writingMode = writingMode
        return config
    }

    private static func evaluate(_ body: String, _ embeds: Set<BrowserExternalEmbedKind>, css extra: String = "",
                                 writingMode: ReaderWritingMode = .horizontal) throws -> BrowserChapterEvaluation {
        let document = try BrowserChapterDocument(input: .currentCompatibility(
            html: "<html><head></head><body>\(body)</body></html>", cssTexts: [css + extra]))
        return document.evaluate(configuration: config(embeds, writingMode: writingMode), writingMode: writingMode)
    }

    private struct Laid {
        let source: String
        let pictures: [Int]
        let images: [DisplayImageItem]
        let list: DisplayList
    }

    /// Lays `body` out with every drawn element given `picture` (nil: nothing drawn).
    private static func lay(_ body: String, picture: UIImage?, css extra: String = "",
                            writingMode: ReaderWritingMode = .horizontal) async throws -> Laid {
        let doc = BrowserLayoutDocument(
            html: "<html><head></head><body>\(body)</body></html>", cssTexts: [css + extra],
            config: config([.mathML, .vectorSVG], writingMode: writingMode),
            imageLoader: { $0.hasPrefix(BrowserExternalRenderRequest.sourcePrefix) ? picture : nil })
        let size = CGSize(width: 300, height: 2000)
        let pages = try await doc.renderPages(containerSize: size)
        let pipeline = try doc.makeLayout(containerSize: size)
        let source = doc.lastSourceText
        let list = DisplayListBuilder.build(for: try #require(pages.first), sourceText: source)
        return Laid(source: source, pictures: pipeline.pictureOffsets, images: list.items.compactMap {
            if case .image(let image) = $0, !image.isBackgroundPaint { return image }
            return nil
        }, list: list)
    }

    private static func picture(width: CGFloat, height: CGFloat, belowBaseline: CGFloat? = nil) -> UIImage {
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return belowBaseline.map { image.withBaselineOffset(fromBottom: $0) } ?? image
    }

    /// Measured, WKWebView iOS 27.2 (the app's fixture S030): a block formula's box is
    /// as wide as its line, the formula centred in it.
    @Test func blockFormulaSpansItsLineWithThePictureCentred() async throws {
        let laid = try await Self.lay("<p>a</p><math display=\"block\"><mi>z</mi></math><p>b</p>",
                                      picture: Self.picture(width: 120, height: 40))
        let image = try #require(laid.images.first)
        #expect(image.rect.rawValue.size == CGSize(width: 300, height: 40), "\(image.rect.rawValue)")
        let tile = try #require(image.tiling).tile
        #expect(tile.size == CGSize(width: 120, height: 40) && abs(tile.midX - image.rect.rawValue.midX) < 0.5,
                "\(tile)")
        // Scaled down to the line when wider, never cut.
        let wide = try await Self.lay("<math display=\"block\"><mi>z</mi></math>",
                                      picture: Self.picture(width: 600, height: 40))
        let wideTile = try #require(wide.images.first?.tiling).tile
        #expect(wideTile.width == 300 && wideTile.height == 20, "\(wideTile)")
        // Inline formulas, an author width, and vertical writing keep the picture's size.
        let sized = try await Self.lay("<math display=\"block\"><mi>z</mi></math>",
                                       picture: Self.picture(width: 120, height: 40), css: "math { width: 150px }")
        #expect(sized.images.first?.rect.rawValue.width == 150)
        let inline = try await Self.lay("<p><math><mi>z</mi></math></p>", picture: Self.picture(width: 120, height: 40))
        #expect(inline.images.first?.rect.rawValue.size == CGSize(width: 120, height: 40))
    }

    /// Measured (S031): an svg with only a viewBox is as wide as its line, its height in
    /// the picture's proportions; one with `width` and `height` keeps them.
    @Test func svgWithoutASizeSpansItsLine() async throws {
        let laid = try await Self.lay("<svg viewBox=\"0 0 300 40\"><rect width=\"300\" height=\"40\"/></svg>",
                                      picture: Self.picture(width: 150, height: 20))
        #expect(laid.images.first?.rect.rawValue.size == CGSize(width: 300, height: 40))
        let sized = try await Self.lay(
            "<svg width=\"150\" height=\"20\" viewBox=\"0 0 300 40\"><rect width=\"300\" height=\"40\"/></svg>",
            picture: Self.picture(width: 150, height: 20))
        #expect(sized.images.first?.rect.rawValue.size == CGSize(width: 150, height: 20))
    }

    @Test func admissionFollowsWhatTheHostDraws() throws {
        let math = "<p>a <math><mi>x</mi></math></p>"
        let prefixed = "<p>a <m:math xmlns:m=\"http://www.w3.org/1998/Math/MathML\"><m:mi>x</m:mi></m:math></p>"
        let vector = "<svg viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>"
        for body in [math, prefixed] {
            #expect(try Self.evaluate(body, []).capabilities.unsupportedFeatures.contains(.mathML))
            #expect(try Self.evaluate(body, [.vectorSVG]).capabilities.unsupportedFeatures.contains(.mathML))
            #expect(try Self.evaluate(body, [.mathML]).capabilities.supported)
        }
        #expect(try Self.evaluate(vector, []).capabilities.unsupportedFeatures.contains(.unsupportedSVG))
        #expect(try Self.evaluate(vector, [.mathML]).capabilities.unsupportedFeatures.contains(.unsupportedSVG))
        #expect(try Self.evaluate(vector, [.vectorSVG]).capabilities.supported)
        // Without support nothing is asked for.
        #expect(try Self.evaluate(math + vector, []).externalRenderRequests.isEmpty)
    }

    @Test func eachDisplayedElementIsAskedForWithItsStyle() throws {
        let body = """
        <p style="color: #ff0000; font-size: 20px">a <math alttext="x squared"><msup><mi>x</mi><mn>2</mn></msup></math></p>\
        <math display="block"><mi>y</mi></math>\
        <svg width="40" height="20px" viewBox="0 0 40 20" aria-label="chart"><title>ignored</title><rect width="40" height="20" fill="currentColor"/><text x="1" y="9">a  b</text></svg>\
        <div style="display: none"><math><mi>z</mi></math></div>\
        <svg aria-hidden="true"><title>hidden</title><circle r="1"/></svg>\
        <math display="block"><mi>y</mi></math>\
        <p><m:math xmlns:m="http://www.w3.org/1998/Math/MathML"><m:mi>w</m:mi></m:math></p>
        """
        let evaluation = try Self.evaluate(body, [.mathML, .vectorSVG])
        #expect(evaluation.capabilities.supported)
        let requests = evaluation.externalRenderRequests
        #expect(requests.map(\.kind) == [.mathML, .mathML, .vectorSVG, .vectorSVG, .mathML, .mathML])
        #expect(requests.allSatisfy { $0.sourceKey.hasPrefix(BrowserExternalRenderRequest.sourcePrefix) })

        let squared = requests[0]
        #expect(squared.fontSize == 20)
        #expect(squared.textColor == .init(red: 1, green: 0, blue: 0, alpha: 1))
        #expect(!squared.usesThemeTextColor)
        #expect(!squared.isBlock)
        #expect(squared.altText == "x squared")
        #expect(squared.markup == "<math alttext=\"x squared\"><msup><mi>x</mi><mn>2</mn></msup></math>")

        let block = requests[1]
        #expect(block.fontSize == 17)
        #expect(block.usesThemeTextColor)
        #expect(block.textColor == .init(red: 0, green: 0, blue: 0, alpha: 1))
        #expect(block.isBlock)
        #expect(block.altText == nil)

        let chart = requests[2]
        #expect(chart.altText == "chart")
        #expect(chart.width == 40 && chart.height == 20)
        // Spaces inside text survive: no pretty printing.
        #expect(chart.markup.contains("<text x=\"1\" y=\"9\">a  b</text>"))
        #expect(chart.markup.hasPrefix("<svg width=\"40\" height=\"20px\" viewbox=\"0 0 40 20\""))
        #expect(requests[3].altText == nil)

        // The same formula in the same style is drawn once: one key.
        #expect(requests[4] == block)
        #expect(requests[0].sourceKey != requests[1].sourceKey)
        #expect(requests[5].markup.hasPrefix("<m:math"))

        // A session made later with a font resolver keeps the list.
        var later = evaluation.configuration
        later.fontResolver = { _, _, _, size in UIFont.systemFont(ofSize: size) }
        #expect(evaluation.rebound(to: later)?.externalRenderRequests == requests)
        // The theme colour changes the key of what uses it, and only that.
        var dark = Self.config([.mathML, .vectorSVG]); dark.textColor = .white
        let redrawn = try BrowserChapterDocument(input: .currentCompatibility(
            html: "<html><head></head><body>\(body)</body></html>", cssTexts: [Self.css])).evaluate(configuration: dark)
            .externalRenderRequests
        #expect(redrawn[0].sourceKey == squared.sourceKey)
        #expect(redrawn[1].sourceKey != block.sourceKey)
    }

    @Test func eachDrawnElementHoldsOnePictureCharacter() async throws {
        let body = "<p>a <math><mi>x</mi></math> b</p><svg viewBox=\"0 0 10 10\"><circle r=\"4\"/></svg>"
            + "<math display=\"block\"><mi>z</mi></math><p>c</p>"
        let drawn = try await Self.lay(body, picture: Self.picture(width: 12, height: 10))
        let missing = try await Self.lay(body, picture: nil)
        #expect(drawn.source == missing.source)
        #expect(drawn.pictures == missing.pictures)
        #expect(drawn.source.filter { $0 == "\u{FFFC}" }.count == 3)
        #expect(drawn.pictures.count == 3)
        #expect(!drawn.source.contains("x") && !drawn.source.contains("z"))
        #expect(drawn.images.count == 3)
        #expect(drawn.images.allSatisfy { $0.source.hasPrefix(BrowserExternalRenderRequest.sourcePrefix) })
        #expect(missing.images.isEmpty)
    }

    /// A picture the host did not draw still holds its place: the space after it stays in
    /// the source text, so no offset after it moves, and is not drawn at the line's start.
    @Test func undrawnPictureKeepsTheSpaceAfterIt() async throws {
        let body = "<p><math><mi>x</mi></math> <span>甲</span></p>"
        for mode in [ReaderWritingMode.horizontal, .verticalRTL] {
            let drawn = try await Self.lay(body, picture: Self.picture(width: 12, height: 10), writingMode: mode)
            let missing = try await Self.lay(body, picture: nil, writingMode: mode)
            #expect(drawn.source.hasPrefix("\u{FFFC} 甲"), "\(mode)")
            #expect(missing.source == drawn.source, "\(mode)")
            #expect(missing.pictures == drawn.pictures, "\(mode)")
            let first = try #require(missing.list.items.lazy.compactMap { item -> DisplayTextItem? in
                if case .text(let text) = item { return text }
                return nil
            }.first)
            let start = mode == .horizontal ? first.rect.rawValue.minX : 300 - first.rect.rawValue.maxX
            #expect(abs(start) < 0.5, "\(mode): the line starts at \(start)")
        }
    }

    /// Admission judges the tree layout builds, with each drawn element as its picture.
    @Test func admissionJudgesThePictureLayoutMeets() throws {
        let vector = "<p>甲<svg viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>乙</p>"
        #expect(try Self.evaluate(vector, [.vectorSVG], writingMode: .verticalRTL).capabilities.supported)
        let ruby = "<p><ruby><math><mi>x</mi></math><rt>注</rt></ruby></p>"
        #expect(try Self.evaluate(ruby, [.mathML]).capabilities.unsupportedFeatures.contains(.ruby))
        // In a base that holds a ruby too.
        let nested = "<p><ruby><math><mi>x</mi></math><ruby>字<rt>じ</rt></ruby><rt>外</rt></ruby></p>"
        #expect(try Self.evaluate(nested, [.mathML]).capabilities.unsupportedFeatures.contains(.ruby))
        // A document made without an evaluation judges with its configuration too.
        let doc = HTMLLayoutDocument(input: .currentCompatibility(
            html: "<html><head></head><body><p>a <math><mi>x</mi></math></p></body></html>", cssTexts: [Self.css]),
            configuration: Self.config([.mathML]), imageLoader: { _ in nil })
        #expect(doc.capabilities().supported)
    }

    /// A formula is one picture: `::first-letter` does not cut into it, at any depth.
    @Test func firstLetterLeavesAFormulaWhole() async throws {
        let css = "p::first-letter { font-size: 200% }"
        for body in ["<p><math><mi>xy</mi></math>z</p>", "<p><span><math><mi>xy</mi></math></span>z</p>"] {
            #expect(try Self.evaluate(body, [.mathML], css: css).externalRenderRequests.count == 1, "\(body)")
            let laid = try await Self.lay(body, picture: Self.picture(width: 12, height: 10), css: css)
            #expect(laid.source.hasPrefix("\u{FFFC}z"), "\(body)")
            #expect(!laid.source.contains("x") && !laid.source.contains("y"), "\(body)")
            #expect(laid.images.count == 1, "\(body)")
        }
    }

    /// A formula displayed as a table cell has no picture to stand in for its cell: the
    /// chapter is turned away, and the anonymous table around it is never drawn as it.
    @Test func formulaAsTableCellIsTurnedAway() throws {
        let body = "<p><math style=\"display: table-cell\"><mi>x</mi></math><span style=\"display: table-cell\">甲</span></p>"
        let evaluation = try Self.evaluate(body, [.mathML])
        #expect(evaluation.capabilities.unsupportedFeatures.contains(.mathML))
        #expect(evaluation.externalRenderRequests.isEmpty)
    }

    /// The key tells apart what is drawn or read differently: display style, and the
    /// alternative text, which an `aria-hidden` ancestor takes away.
    @Test func keyFollowsDisplayAndAlternative() throws {
        let body = "<p>a <math alttext=\"x\"><mi>x</mi></math></p>"
            + "<div class=\"eq\"><math alttext=\"x\"><mi>x</mi></math></div>"
            + "<p><span aria-hidden=\"true\"><math alttext=\"x\"><mi>x</mi></math></span></p>"
        let requests = try Self.evaluate(body, [.mathML], css: ".eq math { display: block }").externalRenderRequests
        #expect(requests.map(\.isBlock) == [false, true, false])
        #expect(requests.map(\.altText) == ["x", "x", nil])
        #expect(Set(requests.map(\.sourceKey)).count == 3)
    }

    /// `display="block"` is mathml.css's default: the author's CSS overrides it.
    @Test func authorDisplayOverridesBlockFormula() throws {
        let body = "<p>a <math display=\"block\" style=\"display: inline\"><mi>x</mi></math> b</p>"
            + "<p>c <math display=\"block\" class=\"in\"><mi>y</mi></math></p><math display=\"BLOCK\"><mi>z</mi></math>"
        let requests = try Self.evaluate(body, [.mathML], css: ".in { display: inline }").externalRenderRequests
        #expect(requests.map(\.isBlock) == [false, false, true])
    }

    /// A formula's picture keeps the share of its height it says is below the baseline,
    /// at the size it is laid out at.
    @Test func inlinePictureKeepsItsShareBelowTheBaseline() async throws {
        func bottom(_ share: CGFloat, width: String = "") async throws -> CGFloat {
            let body = "<p>Ag <math\(width)><mi>x</mi></math> Ag</p>"
            let laid = try await Self.lay(body, picture: Self.picture(width: 10, height: 8, belowBaseline: 8 * share))
            return try #require(laid.images.first).rect.rawValue.maxY
        }
        let onBaseline = try await bottom(0)
        #expect(abs(try await bottom(0.25) - onBaseline - 2) < 0.01)
        #expect(abs(try await bottom(0.5) - onBaseline - 4) < 0.01)
        // Laid out twice as large, it keeps the share.
        let wide = " style=\"width: 20px\""
        let wideOnBaseline = try await bottom(0, width: wide)
        #expect(abs(try await bottom(0.25, width: wide) - wideOnBaseline - 4) < 0.01)
    }

    @Test func spokenTextReadsWhatTheHostNames() async throws {
        let body = "<p>a<math alttext=\"x squared\"><mi>x</mi></math>b<img src=\"pic.png\" alt=\"picture\"/>c</p>"
        let evaluation = try Self.evaluate(body, [.mathML])
        let key = try #require(evaluation.externalRenderRequests.first?.sourceKey)
        let doc = BrowserLayoutDocument(
            html: "<html><head></head><body>\(body)</body></html>", cssTexts: [Self.css],
            config: Self.config([.mathML]),
            imageLoader: { $0 == key || $0 == "pic.png" ? Self.picture(width: 10, height: 8) : nil })
        let size = CGSize(width: 300, height: 2000)
        let page = try #require(try await doc.renderPages(containerSize: size).first)
        let source = doc.lastSourceText
        let list = DisplayListBuilder.build(for: page, sourceText: source)
        let range = NSRange(location: 0, length: (source as NSString).length)
        #expect(list.spokenText(pageText: source, pageRange: range, paragraphRanges: [],
                                alternatives: [key: "x squared"]) == "a x squared bc")
        #expect(list.spokenText(pageText: source, pageRange: range, paragraphRanges: []) == "abc")
    }
}
