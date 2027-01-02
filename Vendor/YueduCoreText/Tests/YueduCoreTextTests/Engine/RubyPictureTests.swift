import Testing
import UIKit
@testable import YueduCoreText

/// A gaiji picture in a ruby's base or reading: Japanese books draw characters no font has as
/// small pictures (the app's fixtures S037 and S037a). In the base the picture is drawn on the
/// base's line at its own used size, the reading over it, and it keeps its one character of the
/// source text, as every picture does; in a reading it is sized by the reading's font and has
/// none. What follows a ruby's last reading, an `rtc` among it, is base text on the line.
struct RubyPictureTests {
    private static let gaiji: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
        UIColor.black.setFill()
        context.fill(CGRect(x: 8, y: 8, width: 48, height: 48))
    }

    private static let css = "p { margin: 0; } img.gaiji { width: 1em; height: 1em; }"

    private func tree(_ body: String, writingMode: ReaderWritingMode = .horizontal) throws -> ComputedStyleNode {
        var metrics = LayoutMetrics()
        return try LegacyCSSFrontend().buildStyleTree(
            html: "<html><body>\(body)</body></html>",
            cssTexts: [],
            config: BrowserLayoutConfig(writingMode: writingMode),
            metrics: &metrics
        ).rootNode
    }

    private func layout(_ body: String, vertical: Bool = false) async throws -> (pages: [PageFragments], doc: BrowserLayoutDocument) {
        try await BrowserLayoutTestSupport.webKitReference(
            body, css: Self.css, vertical: vertical, lang: "ja",
            imageLoader: { $0 == "gaiji.png" ? Self.gaiji : nil })
    }

    @Test func aPictureInARubysBaseIsAccepted() throws {
        for body in [
            "<p><ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby></p>",
            "<p><ruby>漢<img class='gaiji' src='gaiji.png'/><rt>かんじ</rt></ruby></p>",
            "<p><ruby><span><img class='gaiji' src='gaiji.png'/></span><rt>かん</rt></ruby></p>",
        ] {
            #expect(HorizontalRubySupport.validate(try tree(body)).isSupported, "\(body)")
            #expect(VerticalTextSupport.accepts(try tree(body, writingMode: .verticalRTL)), "\(body)")
        }
    }

    @Test func aPictureInAReadingAndTextAfterTheLastReadingAreAccepted() throws {
        for body in [
            "<p><ruby>漢<rt><img class='gaiji' src='gaiji.png'/></rt></ruby></p>",
            "<p><ruby>漢字<rt>か<img class='gaiji' src='gaiji.png'/></rt></ruby></p>",
            "<p><ruby>漢字<rt>かんじ</rt><rtc>カンジ</rtc></ruby></p>",
            "<p><ruby>漢字<rt>かんじ</rt>カンジ</ruby></p>",
        ] {
            #expect(HorizontalRubySupport.validate(try tree(body)).isSupported, "\(body)")
            #expect(VerticalTextSupport.accepts(try tree(body, writingMode: .verticalRTL)), "\(body)")
        }
    }

    @Test func otherPicturesAndAnRtcBeforeAReadingAreRejected() throws {
        for body in [
            "<p><ruby>漢<rt>かん</rt><rtc>カン</rtc>字<rt>じ</rt></ruby></p>",
            "<p><ruby><ruby>漢<rt>かん</rt></ruby><rtc>カン</rtc><rt>かんじ</rt></ruby></p>",
            // An inner ruby's text after its reading, which the outer base would not collect.
            "<p><ruby><ruby>甲<rt>a</rt>乙</ruby><rt>b</rt></ruby>丙</p>",
            // A base or a reading of white space only, an ideographic or no-break space too.
            "<p><ruby>字<rt>\u{3000}</rt></ruby></p>",
            "<p><ruby>字<rt>\u{00A0}</rt></ruby></p>",
            "<p><ruby>\u{3000}<rt>じ</rt></ruby></p>",
            "<p><ruby><img style='float:left' src='gaiji.png'/><rt>かん</rt></ruby></p>",
            "<p><ruby><svg width='10' height='10'><rect width='10' height='10'/></svg><rt>かん</rt></ruby></p>",
        ] {
            #expect(!HorizontalRubySupport.validate(try tree(body)).isSupported, "\(body)")
        }
        // A vector picture is turned away in vertical text wherever it is.
        #expect(!VerticalTextSupport.accepts(try tree(
            "<p><ruby><svg width='10' height='10'><rect width='10' height='10'/></svg><rt>かん</rt></ruby></p>",
            writingMode: .verticalRTL)))
    }

    @Test func aGaijiInAReadingIsSizedByTheReadingsFontAndHasNoSource() async throws {
        let result = try await layout("<p>前<ruby>漢字<rt>か<img class='gaiji' src='gaiji.png'/></rt></ruby>後</p>")
        let source = result.doc.lastSourceText as NSString
        #expect(source.range(of: "前漢字後").location != NSNotFound)
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        // 1em of the reading's 8.5px.
        #expect(abs(picture.rect.rawValue.width - 8.5) < 0.01, "\(picture.rect.rawValue)")
        #expect(abs(picture.rect.rawValue.height - 8.5) < 0.01)
        #expect(picture.sourceRange == source.range(of: "漢字"))
        let base = try #require(BrowserLayoutTestSupport.fragment("漢字", in: result))
        let ka = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first { $0.renderedTextOverride == "か" })
        // Over the base, after か on the reading's line, its bottom on that line's baseline.
        #expect(picture.rect.rawValue.maxY <= base.rect.rawValue.minY + 0.5)
        #expect(picture.rect.rawValue.minX >= ka.rect.rawValue.maxX - 0.5)
        #expect(abs(picture.rect.rawValue.maxY - ka.baselineY) < 0.5)
    }

    @Test func aReadingAPictureStandsInForIsNoPronunciationHint() throws {
        let config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 3000, rootFontSize: 17, fontFamilies: [],
                                         textColor: .black, backgroundColor: .white)
        let html = "<html lang='ja'><body><p>前<ruby>漢字<rt>か<img class='gaiji' src='gaiji.png'/></rt></ruby>"
            + "後<ruby>仮名<rt>かな</rt></ruby></p></body></html>"
        let layout = try HTMLLayoutDocument(html: html, css: [Self.css], configuration: config,
                                            images: ["gaiji.png": Self.gaiji]).prepareContinuous()
        #expect(layout.pronunciationHints.map(\.reading) == ["かな"])
        // Nor one whose picture did not load: what is left of it is not the reading.
        let lost = BrowserLayoutDocument(html: html, cssTexts: [Self.css], config: config, imageLoader: { _ in nil })
        let hints = try lost.makeLayout(containerSize: CGSize(width: 366, height: 3000)).pronunciationHints
        #expect(hints.map(\.reading) == ["かな"])
    }

    /// A reading of a picture that did not load is left with nothing: the base stands alone.
    @Test func aReadingOfAMissingPictureLeavesTheBase() async throws {
        let result = try await BrowserLayoutTestSupport.webKitReference(
            "<p>前<ruby>漢字<rt><img class='gaiji' src='missing.png'/></rt></ruby>後</p>",
            css: Self.css, lang: "ja", imageLoader: { _ in nil })
        #expect((result.doc.lastSourceText as NSString).range(of: "前漢字後").location != NSNotFound)
        #expect(BrowserLayoutTestSupport.fragment("漢字", in: result) != nil)
        #expect(BrowserLayoutTestSupport.fragment("後", in: result) != nil)
    }

    /// An ideographic space is a character of the source, in an `rtc` too.
    @Test func anRtcOfAnIdeographicSpaceKeepsIt() async throws {
        let result = try await layout("<p>甲<ruby>字<rt>じ</rt><rtc>\u{3000}</rtc></ruby>乙</p>")
        #expect((result.doc.lastSourceText as NSString).range(of: "甲字\u{3000}乙").location != NSNotFound,
                "\(result.doc.lastSourceText)")
    }

    @Test func anRtcAfterTheLastReadingIsBaseTextOnTheLine() async throws {
        let result = try await layout("<p>甲<ruby>漢字<rt>かんじ</rt><rtc>カンジ</rtc></ruby>乙</p>")
        let source = result.doc.lastSourceText as NSString
        #expect(source.range(of: "甲漢字カンジ乙").location != NSNotFound)
        let base = try #require(BrowserLayoutTestSupport.fragment("漢字", in: result))
        let rtc = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first {
            source.substring(with: $0.sourceRange).contains("カンジ") && $0.renderedTextOverride == nil
        })
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first { $0.renderedTextOverride == "かんじ" })
        // At the base's size, on its baseline, after it; the reading over 漢字 alone.
        #expect(abs(rtc.baselineY - base.baselineY) < 0.5)
        #expect(rtc.rect.rawValue.minX >= base.rect.rawValue.maxX - 0.5)
        #expect(abs(rtc.font.pointSize - base.font.pointSize) < 0.01)
        #expect(abs(reading.rect.rawValue.midX - base.rect.rawValue.midX) < 1)
    }

    @Test func aGaijiBaseIsDrawnAsAPictureUnderItsReading() async throws {
        let result = try await layout("<p>前<ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby>後</p>")
        let source = result.doc.lastSourceText as NSString
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        #expect(picture.source == "gaiji.png")
        // 1em of 17px, its bottom on the line's baseline.
        #expect(abs(picture.rect.rawValue.width - 17) < 0.01)
        #expect(abs(picture.rect.rawValue.height - 17) < 0.01)
        #expect(source.substring(with: picture.sourceRange) == "\u{FFFC}")
        let before = try #require(BrowserLayoutTestSupport.fragment("前", in: result))
        let after = try #require(BrowserLayoutTestSupport.fragment("後", in: result))
        #expect(abs(picture.rect.rawValue.maxY - before.baselineY) < 0.5)
        #expect(picture.rect.rawValue.minX >= before.rect.rawValue.maxX - 0.5)
        #expect(after.rect.rawValue.minX >= picture.rect.rawValue.maxX - 0.5)
        // The reading over it, centred on it.
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(result.pages).first {
            $0.renderedTextOverride == "かん" || ($0.sourceRange == picture.sourceRange && $0.rect.rawValue.maxY <= picture.rect.rawValue.minY + 0.5)
        })
        #expect(reading.rect.rawValue.maxY <= picture.rect.rawValue.minY + 0.5)
        #expect(abs(reading.rect.rawValue.midX - picture.rect.rawValue.midX) < 1)
        // No text fragment draws the picture's character.
        #expect(!BrowserLayoutTestSupport.allTextFragments(result.pages).contains {
            $0.sourceRange == picture.sourceRange && $0.rect.rawValue.minY >= picture.rect.rawValue.minY - 0.5
                && $0.renderedTextOverride == nil
        })
    }

    @Test func textAndAGaijiShareOneBase() async throws {
        let result = try await layout("<p><ruby>漢<img class='gaiji' src='gaiji.png'/><rt>かんじ</rt></ruby></p>")
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        let han = try #require(BrowserLayoutTestSupport.fragment("漢", in: result))
        #expect(abs(picture.rect.rawValue.minX - han.rect.rawValue.maxX) < 0.5)
        #expect(abs(picture.rect.rawValue.maxY - han.baselineY) < 0.5)
    }

    @Test func aGaijiStandsUprightInAVerticalBase() async throws {
        let result = try await layout("<p>前<ruby><img class='gaiji' src='gaiji.png'/><rt>かん</rt></ruby>後</p>", vertical: true)
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(result.pages).first)
        #expect(picture.writingMode == .verticalRTL)
        #expect(abs(picture.documentRect.rawValue.width - 17) < 0.01)
        #expect(abs(picture.documentRect.rawValue.height - 17) < 0.01)
    }

    @Test func aGaijiThatDoesNotLoadKeepsItsCharacter() async throws {
        let result = try await BrowserLayoutTestSupport.webKitReference(
            "<p>前<ruby><img class='gaiji' src='missing.png'/><rt>かん</rt></ruby>後</p>",
            css: Self.css, lang: "ja", imageLoader: { _ in nil })
        let source = result.doc.lastSourceText as NSString
        #expect(source.range(of: "前\u{FFFC}後").location != NSNotFound)
        #expect(BrowserLayoutTestSupport.allImageFragments(result.pages).isEmpty)
        #expect(BrowserLayoutTestSupport.fragment("後", in: result) != nil)
        // Inside an inline element too.
        // The ruby takes in the character of a picture that did not load: its reading, and an
        // anchor on it, are where the ruby is.
        let anchored = try await BrowserLayoutTestSupport.webKitReference(
            "<p>前<ruby id='r'><img class='gaiji' src='missing.png'/>字<rt>じ</rt></ruby>後</p>",
            css: Self.css, lang: "ja", imageLoader: { _ in nil })
        let anchoredSource = anchored.doc.lastSourceText as NSString
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(anchored.pages)
            .first { $0.renderedTextOverride == "じ" })
        #expect(reading.sourceRange == anchoredSource.range(of: "\u{FFFC}字"), "\(reading.sourceRange)")
        let wrapped = try await BrowserLayoutTestSupport.webKitReference(
            "<p>前<ruby><span><img class='gaiji' src='missing.png'/></span><rt>かん</rt></ruby>後</p>",
            css: Self.css, lang: "ja", imageLoader: { _ in nil })
        #expect((wrapped.doc.lastSourceText as NSString).range(of: "前\u{FFFC}後").location != NSNotFound)
        #expect(BrowserLayoutTestSupport.fragment("後", in: wrapped) != nil)
    }
}
