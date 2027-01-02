import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// PLAN 1-9c: `audio` with controls, `iframe`, `object`, `embed` and `canvas`, laid out
/// as WKWebView lays them out with content scripts off (iOS 27.2, `EmbeddedContent`):
/// - an audio with controls is a 250 by 31 inline bar, with a source or without;
/// - a frame is an inline box with a 2px inset border, 300 by 150 unless sized
///   (`frameborder="0"` drops the border), and never shows its children;
/// - an object of a picture type is the picture; one of any other type shows its
///   fallback content; an embed of a picture type is the picture, of any other type
///   an empty box;
/// - a canvas is an empty 300 by 150 box unless sized, and never shows its children.
@MainActor
struct EmbeddedContentTests {
    private static func config(_ kinds: Set<EPUBMediaKind>) -> BrowserLayoutConfig {
        var config = BrowserLayoutConfig(renderWidth: 366, renderHeight: 3000, rootFontSize: 17, fontFamilies: [],
                                         textColor: .black, backgroundColor: .white)
        config.supportedMediaKinds = kinds
        return config
    }

    private static func html(_ body: String) -> String {
        "<html><head></head><body style=\"margin:0;line-height:1.5\">\(body)</body></html>"
    }

    private static func reasons(_ body: String, _ kinds: Set<EPUBMediaKind> = [.video]) -> [UnsupportedFeature] {
        BrowserLayoutCapabilityScanner.scan(input: .currentCompatibility(html: html(body), cssTexts: []),
                                            configuration: config(kinds)).unsupportedFeatures
    }

    private struct Layout {
        let pictures: [ImageFragment]
        let texts: [String]
        let fills: [FillFragment]
        let media: [EPUBMediaAttachment]
    }

    private static func layout(_ body: String, _ kinds: Set<EPUBMediaKind> = [.video],
                               images: [String: UIImage] = [:]) async throws -> Layout {
        let configuration = config(kinds)
        let doc = BrowserLayoutDocument(html: html(body), cssTexts: [], config: configuration,
                                        imageLoader: { images[$0] })
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 3000))
        let source = doc.lastSourceText as NSString
        let texts = BrowserLayoutTestSupport.allTextFragments(pages).compactMap { fragment -> String? in
            guard fragment.sourceRange.length > 0, NSMaxRange(fragment.sourceRange) <= source.length else { return nil }
            return source.substring(with: fragment.sourceRange)
        }
        var fills: [FillFragment] = []
        func collect(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill): fills.append(fill)
                case .group(let children): collect(children)
                default: break
                }
            }
        }
        pages.forEach { collect($0.fragments) }
        let pipeline = try doc.makeLayout(containerSize: CGSize(width: 366, height: 3000))
        return Layout(pictures: BrowserLayoutTestSupport.allImageFragments(pages).filter { !$0.isBackgroundPaint },
                      texts: texts, fills: fills,
                      media: pipeline.mediaAttachments.sorted { $0.key < $1.key }.map(\.value))
    }

    /// The gray level of one pixel of `image`, 0 to 1.
    private static func gray(_ image: CGImage, x: Int, y: Int) -> CGFloat? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return CGFloat(pixel[0]) / 255
    }

    @Test func canvasObjectsAndEmbedsNeedNoHost() async throws {
        let body = """
            <p>Before.</p>
            <canvas width="200" height="100"><p>Canvas fallback</p></canvas>
            <object type="application/x-shockwave-flash" data="game.swf" width="300" height="120"><p>Object fallback</p></object>
            <embed type="application/pdf" src="manual.pdf" width="300" height="120"/>
            <canvas></canvas>
            <embed type="application/pdf" src="manual.pdf"/>
            <object type="application/x-unknown" data="thing.bin" width="200"></object>
            """
        #expect(Self.reasons(body).isEmpty)
        let layout = try await Self.layout(body)
        #expect(layout.texts.joined().contains("Object fallback"), "an object that loads nothing shows its fallback")
        #expect(!layout.texts.joined().contains("Canvas fallback"), "a canvas never shows its children")
        let sizes = layout.pictures.map { $0.rect.rawValue.size }
        // An unsized embed, and an object with no fallback, are 300 by 150 boxes, each
        // dimension taken on its own (WKWebView iOS 27.2).
        #expect(sizes == [CGSize(width: 200, height: 100), CGSize(width: 300, height: 120), CGSize(width: 300, height: 150),
                          CGSize(width: 300, height: 150), CGSize(width: 200, height: 150)], "\(sizes)")
        #expect(layout.media.isEmpty)
    }

    @Test func anAudioWithControlsIsABarTheHostPlays() async throws {
        let body = """
            <audio controls="controls" title="Evening song"><source src="evening.m4a" type="audio/mp4"/><p>Audio fallback</p></audio>
            <audio src="chime.m4a"><p>Silent fallback</p></audio>
            """
        #expect(Self.reasons(body) == [.scriptedInteractive], "a host that plays no audio turns it away")
        #expect(Self.reasons(body, [.video, .audio]).isEmpty)
        let layout = try await Self.layout(body, [.video, .audio])
        #expect(layout.media == [EPUBMediaAttachment(kind: .audio, sourceHref: "evening.m4a",
                                                     mediaType: "audio/mp4", title: "Evening song")])
        #expect(layout.pictures.map { $0.rect.rawValue.size } == [CGSize(width: 250, height: 31)])
        #expect(layout.texts.allSatisfy { !$0.contains("fallback") }, "\(layout.texts)")
        // WKWebView's controls (iOS 27.2): a gray bar, a light play button, a white knob.
        let image = try #require(layout.pictures.first?.image?.cgImage)
        let scale = CGFloat(image.width) / 250
        func shade(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
            try #require(Self.gray(image, x: Int(x * scale), y: Int(y * scale)))
        }
        let bar = try shade(150, 5), play = try shade(19, 15.5), knob = try shade(82, 15.5), corner = try shade(0.5, 0.5)
        #expect(abs(bar - 135 / 255) < 0.02, "the bar: \(bar)")
        #expect(abs(play - 226 / 255) < 0.02, "the play button: \(play)")
        #expect(knob > 0.98, "the knob: \(knob)")
        #expect(corner < 0.05, "a rounded corner leaves the page showing: \(corner)")
    }

    @Test func anAudioWithControlsAndNoSourceIsABarWithNothingToPlay() async throws {
        let body = "<audio controls=\"controls\"><p>Audio fallback</p></audio>"
        #expect(Self.reasons(body).isEmpty)
        let layout = try await Self.layout(body)
        #expect(layout.pictures.map { $0.rect.rawValue.size } == [CGSize(width: 250, height: 31)])
        #expect(layout.media.isEmpty)
        #expect(layout.texts.allSatisfy { !$0.contains("fallback") })
    }

    @Test func aFrameIsABorderedBox() async throws {
        let page = "<iframe src=\"https://example.invalid/player/42\" width=\"300\" height=\"170\" title=\"Player\"></iframe>"
        #expect(Self.reasons(page) == [.scriptedInteractive], "a host that loads no web page turns it away")
        let layout = try await Self.layout(page, [.video, .webPage])
        #expect(layout.media == [EPUBMediaAttachment(kind: .webPage, sourceHref: "https://example.invalid/player/42",
                                                     title: "Player")])
        // The border is drawn into the picture: an inline picture paints none of its own.
        let picture = try #require(layout.pictures.first)
        #expect(picture.rect.rawValue.size == CGSize(width: 304, height: 174), "\(picture.rect.rawValue)")
        let image = try #require(picture.image?.cgImage)
        let topLeft = try #require(Self.gray(image, x: image.width / 2, y: 0))
        let bottomRight = try #require(Self.gray(image, x: image.width / 2, y: image.height - 1))
        // Black is too dark to darken: WebKit paints the top and left 84 and the bottom and right 168.
        #expect(abs(topLeft - 84 / 255) < 0.02, "the top and left (WebKit: 84): \(topLeft)")
        #expect(abs(bottomRight - 168 / 255) < 0.02, "the bottom and right (WebKit: 168): \(bottomRight)")
    }

    @Test func aFrameOfAVideoFilePlaysAsAVideo() async throws {
        let body = "<iframe src=\"clip.mp4\" width=\"320\" height=\"180\" title=\"A short clip\"></iframe>"
        #expect(Self.reasons(body).isEmpty)
        let layout = try await Self.layout(body)
        #expect(layout.media == [EPUBMediaAttachment(kind: .video, sourceHref: "clip.mp4", title: "A short clip")])
        #expect(layout.pictures.first?.rect.rawValue.size == CGSize(width: 324, height: 184))
    }

    @Test func otherFramesAreEmptyBoxesAndNeverShowTheirChildren() async throws {
        let body = """
            <iframe src="other.xhtml" width="200" height="100"><p>Frame fallback</p></iframe>
            <iframe src="https://example.invalid/pixel" width="1" height="1"></iframe>
            <iframe src="https://example.invalid/x" frameborder="0" width="100" height="50"></iframe>
            """
        #expect(Self.reasons(body) == [.scriptedInteractive], "the borderless page is still a page to load")
        #expect(Self.reasons(body, [.video, .webPage]).isEmpty)
        let layout = try await Self.layout(body, [.video, .webPage])
        #expect(!layout.texts.joined().contains("Frame fallback"))
        #expect(layout.pictures.map { $0.rect.rawValue.size }
                == [CGSize(width: 204, height: 104), CGSize(width: 5, height: 5), CGSize(width: 100, height: 50)],
                "the 2px border counts, frameborder=0 has none")
        #expect(layout.media.map(\.kind) == [.webPage], "only the page with a size is a card")
    }

    @Test func anObjectWhosePictureIsMissingShowsItsFallback() async throws {
        let body = "<object type=\"image/png\" data=\"missing.png\" width=\"240\" height=\"160\"><p>Picture fallback</p></object>"
        let layout = try await Self.layout(body)
        #expect(layout.texts.joined().contains("Picture fallback"))
        #expect(layout.pictures.isEmpty)
    }

    @Test func aBookAskingForAHugeBoxDoesNotAllocateIt() async throws {
        let body = """
            <canvas width="10000000000000000000" height="100"></canvas>
            <iframe src="https://example.invalid/p" width="1e30" height="1e30"></iframe>
            <embed src="x.bin" width="inf" height="nan"/>
            """
        let layout = try await Self.layout(body, [.video, .webPage])
        #expect(layout.pictures.count == 3)
        for picture in layout.pictures {
            let image = try #require(picture.image?.cgImage)
            #expect(CGFloat(image.width * image.height) <= MediaPlaceholderRenderer.maxPixels * 1.01,
                    "\(image.width)×\(image.height)")
        }
        #expect(layout.pictures[0].image?.size == CGSize(width: MediaPlaceholderRenderer.maxDimension, height: 100))
    }

    /// Admission reads the tree layout meets: what a canvas stands in for, or a hidden
    /// element, asks nothing of the host.
    @Test func admissionAsksOnlyForCardsLayoutMakes() async throws {
        #expect(Self.reasons("<canvas><audio controls=\"controls\" src=\"a.m4a\"></audio></canvas>").isEmpty)
        #expect(Self.reasons("<div style=\"display:none\"><audio controls=\"controls\" src=\"a.m4a\"></audio></div>").isEmpty)
        #expect(Self.reasons("<object data=\"game.swf\"><audio controls=\"controls\" src=\"a.m4a\"></audio></object>")
                == [.scriptedInteractive], "an object's fallback is laid out")
        // A picture's fallback is laid out when the picture is missing, which only layout knows.
        #expect(Self.reasons("<object type=\"image/png\" data=\"p.png\"><audio controls=\"controls\" src=\"a.m4a\"></audio></object>")
                == [.scriptedInteractive])
    }

    @Test func aVideoNeedsAHostThatPlaysVideo() async throws {
        let body = "<video src=\"clip.mp4\" width=\"320\" height=\"180\"></video>"
        #expect(Self.reasons(body).isEmpty)
        #expect(Self.reasons(body, []) == [.scriptedInteractive])
        #expect(Self.reasons("<video><p>No source</p></video>", []).isEmpty)
    }

    /// A frame's border is added to the size it is given however it is given; with
    /// `box-sizing: border-box` the size already holds it.
    @Test func aFrameSizedByCSSKeepsItsBorderOutside() async throws {
        let percent = try await Self.layout("<iframe style=\"width:50%;height:100px\"></iframe>")
        #expect(percent.pictures.first?.rect.rawValue.size == CGSize(width: 187, height: 104))
        // An axis CSS leaves unset keeps the default 150, not the picture's proportions.
        let widthOnly = try await Self.layout("<iframe style=\"width:50%\"></iframe>")
        #expect(widthOnly.pictures.first?.rect.rawValue.size == CGSize(width: 187, height: 154))
        let borderBox = try await Self.layout("<iframe style=\"box-sizing:border-box;width:200px;height:100px\"></iframe>")
        #expect(borderBox.pictures.first?.rect.rawValue.size == CGSize(width: 200, height: 100))
    }

    @Test func aHugeCSSBorderDoesNotAllocateIt() async throws {
        let layout = try await Self.layout("<iframe style=\"border: 30000000px solid\"></iframe>")
        let image = try #require(layout.pictures.first?.image?.cgImage)
        #expect(CGFloat(image.width * image.height) <= MediaPlaceholderRenderer.maxPixels * 1.01,
                "\(image.width)×\(image.height)")
    }

    /// A vertical chapter takes a frame sized in `em`: its border is added in points.
    @Test func aFrameInAVerticalChapterKeepsAWidthItTakes() async throws {
        var config = Self.config([.video])
        config.writingMode = .verticalRTL
        let html = Self.html("<p>甲<iframe style=\"width:10em\"></iframe>乙</p>")
        let document = try BrowserChapterDocument(input: .currentCompatibility(html: html, cssTexts: []))
        #expect(document.evaluate(configuration: config, writingMode: .verticalRTL).capabilities.supported)
        let doc = BrowserLayoutDocument(html: html, cssTexts: [], config: config)
        _ = try await doc.renderPages(containerSize: CGSize(width: 366, height: 700))
    }

    /// A vertical chapter takes an audio bar and a video. The bar stands at its own width and
    /// height, centred on its column, as WKWebView (iOS 27.2) sets it; the video's card is
    /// the block it is in horizontal writing (`UserAgentStyle`), standing in a column of its own.
    @Test func mediaInAVerticalChapter() async throws {
        var config = Self.config([.video, .audio])
        config.writingMode = .verticalRTL
        let html = Self.html("<p>音<audio controls=\"controls\" src=\"a.mp3\"></audio>影<video src=\"clip.mp4\" width=\"200\" height=\"100\"></video>末</p>")
        let document = try BrowserChapterDocument(input: .currentCompatibility(html: html, cssTexts: []))
        #expect(document.evaluate(configuration: config, writingMode: .verticalRTL).capabilities.supported)
        let doc = BrowserLayoutDocument(html: html, cssTexts: [], config: config)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 700))
        let pictures = BrowserLayoutTestSupport.allImageFragments(pages).filter { !$0.isBackgroundPaint }
        let horizontal = try await Self.layout("<p>影<video src=\"clip.mp4\" width=\"200\" height=\"100\"></video>末</p>")
        #expect(pictures.map(\.rect.rawValue.size) == [CGSize(width: 250, height: 31)] + horizontal.pictures.map(\.rect.rawValue.size))
        let audio = try #require(pictures.first?.rect.rawValue)
        let firstPage = try #require(pages.first)
        let column = try #require(BrowserLayoutTestSupport.allTextFragments([firstPage])
            .first { $0.sourceRange.location == 0 }?.rect.rawValue)
        #expect(abs(audio.midX - column.midX) < 0.5 && abs(audio.minY - column.maxY) < 0.5, "\(audio) \(column)")
        let pipeline = try doc.makeLayout(containerSize: CGSize(width: 366, height: 700))
        #expect(Set(pipeline.mediaAttachments.values.map(\.kind)) == [.audio, .video])
    }

    /// Admission judges an embedding element in a ruby as layout meets it, a picture, which
    /// a ruby does not hold; and a video with nothing to play stays out of vertical text.
    @Test func embeddingInRubyAndSilentVideoAreTurnedAway() async throws {
        for mode in [ReaderWritingMode.horizontal, .verticalRTL] {
            var config = Self.config([.video, .audio])
            config.writingMode = mode
            for body in ["<p><ruby>字<audio controls=\"controls\" src=\"a.mp3\"></audio><rt>じ</rt></ruby></p>",
                         "<p><ruby>字<iframe src=\"x.html\"></iframe><rt>じ</rt></ruby></p>"] {
                let document = try BrowserChapterDocument(input: .currentCompatibility(html: Self.html(body), cssTexts: []))
                #expect(!document.evaluate(configuration: config, writingMode: mode).capabilities.supported, "\(mode) \(body)")
            }
        }
        // After the last annotation, in vertical text, where the media pass makes it a picture.
        var verticalAudio = Self.config([.video, .audio])
        verticalAudio.writingMode = .verticalRTL
        let trailing = try BrowserChapterDocument(input: .currentCompatibility(html: Self.html(
            "<p><ruby>字<rt>じ</rt><audio controls=\"controls\" src=\"a.mp3\"></audio></ruby></p>"), cssTexts: []))
        #expect(!trailing.evaluate(configuration: verticalAudio, writingMode: .verticalRTL).capabilities.supported)
        // An object that shows its fallback is that fallback, the base's text.
        for mode in [ReaderWritingMode.horizontal, .verticalRTL] {
            var config = Self.config([.video])
            config.writingMode = mode
            let fallback = try BrowserChapterDocument(input: .currentCompatibility(html: Self.html(
                "<p><ruby><object data=\"game.swf\">字</object><rt>じ</rt></ruby></p>"), cssTexts: []))
            #expect(fallback.evaluate(configuration: config, writingMode: mode).capabilities.supported, "\(mode)")
        }
        var vertical = Self.config([.video])
        vertical.writingMode = .verticalRTL
        let silent = try BrowserChapterDocument(input: .currentCompatibility(html: Self.html("<p>甲<video>代替</video>乙</p>"), cssTexts: []))
        #expect(silent.evaluate(configuration: vertical, writingMode: .verticalRTL).capabilities.supported)
        let playing = try BrowserChapterDocument(input: .currentCompatibility(
            html: Self.html("<p>甲<video src=\"clip.mp4\"></video>乙</p>"), cssTexts: []))
        #expect(playing.evaluate(configuration: vertical, writingMode: .verticalRTL).capabilities.supported)
    }

    /// WebKit lays out none of a video's children. One with nothing to play (no source, or a
    /// host that plays no video) is an empty box of its `width` and `height`, 300 by 150 by
    /// default, in either writing mode, and it holds one character of the source as a picture does.
    @Test(arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func aVideoWithNothingToPlayIsAnEmptyBox(mode: ReaderWritingMode) async throws {
        let cases: [(String, Set<EPUBMediaKind>, CGSize)] = [
            ("<video><p>代替</p></video>", [.video], CGSize(width: 300, height: 150)),
            ("<video src=\"clip.mp4\" width=\"200\" height=\"100\">代替</video>", [], CGSize(width: 200, height: 100)),
        ]
        for (video, kinds, size) in cases {
            var config = Self.config(kinds)
            config.writingMode = mode
            let doc = BrowserLayoutDocument(html: Self.html("<p>甲</p>\(video)<p>乙</p>"), cssTexts: [], config: config)
            let pages = try await doc.renderPages(containerSize: CGSize(width: 366, height: 700))
            #expect(doc.lastSourceText == "甲\u{FFFC}乙", "\(video) \(mode)")
            let pictures = BrowserLayoutTestSupport.allImageFragments(pages).filter { !$0.isBackgroundPaint }
            #expect(pictures.map(\.rect.rawValue.size) == [size], "\(video) \(mode)")
            let pipeline = try doc.makeLayout(containerSize: CGSize(width: 366, height: 700))
            #expect(pipeline.mediaAttachments.isEmpty, "\(video) \(mode)")
        }
    }

    /// WebKit shows a frame's `srcdoc` whatever its `src`: it is not laid out here, so the
    /// frame is an empty box and never plays its `src`.
    @Test func aFrameWithSrcdocNeverLoadsItsSrc() async throws {
        let body = "<iframe srcdoc=\"&lt;p&gt;Hello&lt;/p&gt;\" src=\"clip.mp4\" width=\"200\" height=\"60\"></iframe>"
        #expect(Self.reasons(body, []).isEmpty)
        let layout = try await Self.layout(body)
        #expect(layout.media.isEmpty)
        #expect(layout.pictures.first?.rect.rawValue.size == CGSize(width: 204, height: 64))
    }

    /// Through the public API too, an object whose picture is missing shows its fallback:
    /// its picture is not a resource layout cannot do without.
    @Test func thePublicDocumentLaysOutAnObjectWithoutItsPicture() throws {
        let html = Self.html("<object type=\"image/png\" data=\"missing.png\"><p>Picture fallback</p></object><img src=\"a.png\"/>")
        #expect(try HTMLResourceReferences.imageSources(in: html, includingFallbackPictures: false) == ["a.png"])
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 10, height: 10), color: .gray)
        let layout = try HTMLLayoutDocument(html: html, configuration: Self.config([.video]),
                                            images: ["a.png": image]).prepareContinuous()
        #expect(layout.paragraphRanges.count >= 1)
    }

    @Test func resourceDiscoveryFindsPicturesObjectsAndEmbedsShow() throws {
        let sources = try HTMLResourceReferences.imageSources(in: Self.html("""
            <object type="image/png" data="a.png"></object><object data="b.jpg"></object>
            <object type="application/x-shockwave-flash" data="c.swf"></object><embed src="d.png"/><embed src="e.pdf"/>
            """))
        #expect(sources == ["a.png", "b.jpg", "d.png"])
    }

    @Test func objectsAndEmbedsOfPicturesShowThePicture() async throws {
        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 120, height: 80), color: .gray)
        let body = """
            <object type="image/png" data="picture.png" width="240" height="160"><p>Picture fallback</p></object>
            <embed type="image/png" src="picture.png" width="240" height="160"/>
            <embed src="picture.png"/>
            """
        #expect(Self.reasons(body).isEmpty)
        let layout = try await Self.layout(body, images: ["picture.png": picture])
        #expect(layout.pictures.map(\.source) == ["picture.png", "picture.png", "picture.png"])
        #expect(layout.pictures.map { $0.rect.rawValue.size }
                == [CGSize(width: 240, height: 160), CGSize(width: 240, height: 160), CGSize(width: 120, height: 80)])
        #expect(!layout.texts.joined().contains("Picture fallback"))
    }
}
