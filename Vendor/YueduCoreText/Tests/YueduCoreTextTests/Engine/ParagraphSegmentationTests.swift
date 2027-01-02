import Testing
import UIKit
@testable import YueduCoreText
import YueduCoreTextTypography

/// `BrowserLayoutConfig.paragraphSegmenter`: the client splits a paragraph into blocks of
/// its own and styles them, a dialogue bubble say, and the chapter's text and every offset
/// into it stay as written.
@Suite("Splitting paragraphs for the client")
@MainActor
struct ParagraphSegmentationTests {
    private struct Laid {
        let pages: [PageFragments]
        let sourceText: String
        let diagnostics: [CSSFrontendDiagnostic]
        let offered: [BrowserParagraph]

        var lists: [DisplayList] { pages.map { DisplayListBuilder.build(for: $0, sourceText: sourceText) } }
        var texts: [TextFragment] { BrowserLayoutTestSupport.allTextFragments(pages) }

        func text(at location: Int) -> TextFragment? {
            texts.first { NSLocationInRange(location, $0.sourceRange) }
        }

        var decoratedFills: [DisplayFillItem] {
            lists.flatMap { list in
                list.items.compactMap { item -> DisplayFillItem? in
                    guard case .fill(let fill) = item, fill.hostDecoration != nil else { return nil }
                    return fill
                }
            }
        }
    }

    private func configuration(height: CGFloat, writingMode: ReaderWritingMode = .horizontal, styling: Bool,
                               transform: ((NSMutableAttributedString) -> Void)? = nil,
                               cjk: CJKTypographyStyle? = nil) -> BrowserLayoutConfig {
        var config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: height, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.writingMode = writingMode
        config.cjkTypographyStyle = cjk
        // The reader's text styling: runs are then shaped from the chapter's styled snapshot.
        if styling { config.textTransform = transform ?? { _ in } }
        return config
    }

    private func layout(_ body: String, height: CGFloat = 400, writingMode: ReaderWritingMode = .horizontal,
                        styling: Bool = false, transform: ((NSMutableAttributedString) -> Void)? = nil,
                        cjk: CJKTypographyStyle? = nil, paragraphSpacing: CGFloat = 0, loadsPictures: Bool = false,
                        segment: (([BrowserParagraph]) -> [BrowserParagraphSegmentation])?) async throws -> Laid {
        var config = configuration(height: height, writingMode: writingMode, styling: styling, transform: transform,
                                   cjk: cjk)
        config.paragraphSpacing = paragraphSpacing
        var offered: [BrowserParagraph] = []
        var diagnostics: [CSSFrontendDiagnostic] = []
        config.onDiagnostic = { diagnostics.append($0) }
        if let segment {
            config.paragraphSegmenter = { paragraphs in
                offered = paragraphs
                return segment(paragraphs)
            }
        }
        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 12, height: 12), color: .gray)
        let doc = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>", cssTexts: [], config: config,
                                        imageLoader: loadsPictures ? { _ in picture } : nil)
        let pages = try await doc.renderPages(containerSize: CGSize(width: 300, height: height))
        return Laid(pages: pages, sourceText: doc.lastSourceText, diagnostics: diagnostics, offered: offered)
    }

    /// `body` laid out as one scroll document's layout.
    private func scrollDocumentLayout(_ body: String,
                                      segment: (([BrowserParagraph]) -> [BrowserParagraphSegmentation])?) throws
        -> BrowserContinuousLayout {
        var config = configuration(height: 400, styling: false)
        config.paragraphSegmenter = segment
        let doc = HTMLLayoutDocument(input: .currentCompatibility(html: "<html><body>\(body)</body></html>", cssTexts: []),
                                     configuration: config, imageLoader: { _ in nil })
        return try doc.prepareContinuous()
    }

    /// `body` as one scroll document.
    private func scrollDocument(_ body: String, styling: Bool = false,
                                segment: (([BrowserParagraph]) -> [BrowserParagraphSegmentation])?) throws
        -> BrowserScrollDocument {
        var config = configuration(height: 400, styling: styling)
        config.paragraphSegmenter = segment
        let doc = HTMLLayoutDocument(input: .currentCompatibility(html: "<html><body>\(body)</body></html>", cssTexts: []),
                                     configuration: config, imageLoader: { _ in nil })
        return try doc.prepareContinuous().makeDocument()
    }

    /// `list` drawn on white, as bytes.
    private func pixels(_ list: DisplayList, size: CGSize = CGSize(width: 300, height: 60)) -> Data {
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            list.draw(in: context.cgContext)
        }
        return image.pngData() ?? Data()
    }

    /// A ruby's reading: mapped to its whole base, not character by character.
    private func isReading(_ fragment: TextFragment) -> Bool {
        if case .linear = fragment.sourceMapping { return false }
        return true
    }

    private func hidingQuotes(_ paragraphs: [BrowserParagraph]) -> [BrowserParagraphSegmentation] {
        let range = paragraphs[0].sourceRange
        return [BrowserParagraphSegmentation(
            paragraph: 0, pieces: [BrowserParagraphPiece(sourceRange: range)],
            hiddenRanges: [NSRange(location: range.location, length: 1),
                           NSRange(location: NSMaxRange(range) - 1, length: 1)])]
    }

    /// `paragraph` cut before each of `cuts`, piece `i` made by `piece(i, range)`.
    private func cut(_ paragraph: BrowserParagraph, before cuts: [String],
                     piece: (Int, NSRange) -> BrowserParagraphPiece = { BrowserParagraphPiece(sourceRange: $1) })
        -> [BrowserParagraphPiece] {
        let text = paragraph.text as NSString
        var starts = [0] + cuts.map { text.range(of: $0).location }
        starts.append(text.length)
        return starts.indices.dropLast().map { index in
            piece(index, NSRange(location: paragraph.sourceRange.location + starts[index],
                                 length: starts[index + 1] - starts[index]))
        }
    }

    @Test("a split paragraph keeps its text and offsets, each piece starting a line")
    func splitKeepsTextAndOffsets() async throws {
        let body = "<p>甲說：「你好<em>朋友</em>。」他走了。</p>"
        let whole = try await layout(body, segment: nil)
        let split = try await layout(body) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「", "他"]))]
        }
        #expect(split.offered == [BrowserParagraph(sourceRange: NSRange(location: 0, length: 14),
                                                   text: "甲說：「你好朋友。」他走了。", tag: "p")])
        #expect(split.sourceText == whole.sourceText)
        #expect(BrowserLayoutTestSupport.visibleText(split.pages, sourceText: split.sourceText)
            == BrowserLayoutTestSupport.visibleText(whole.pages, sourceText: whole.sourceText))
        let text = split.sourceText as NSString
        let baselines = ["甲", "「", "他"].map { split.text(at: text.range(of: $0).location)?.baselineY ?? -1 }
        #expect(baselines[0] > 0 && baselines[0] < baselines[1] && baselines[1] < baselines[2])
        // The emphasis keeps its run: 朋友 is still its own node.
        let friend = try #require(split.text(at: text.range(of: "朋").location))
        let you = try #require(split.text(at: text.range(of: "你").location))
        #expect(friend.nodeID != you.nodeID)
        #expect(friend.baselineY == you.baselineY)
    }

    @Test("blocks of text, pictures and ruby in the normal flow are offered")
    func offersParagraphs() async throws {
        let body = """
        <h1>第一章</h1><p>正文<ruby>漢<rt>かん</rt></ruby></p><ul><li>項目</li></ul>\
        <table><tr><td>格</td></tr></table><div style="float: left">浮動</div><p>二<img src="a.png">三</p>\
        <p>甲<span style="display: inline-block">乙</span></p><p>丙<q>丁</q></p>\
        <p>戊<span style="border: 1px solid">己</span></p><p><img src="b.png"></p>
        """
        let laid = try await layout(body, loadsPictures: true) { _ in [] }
        #expect(laid.offered.map(\.tag) == ["h1", "p", "p"])
        #expect(laid.offered.map(\.text) == ["第一章", "正文漢", "二\u{FFFC}三"])
    }

    @Test("a picture stays whole in its piece, one at either end with the piece beside it, loaded or not",
          arguments: [true, false])
    func picturesGoWithTheirPieces(loads: Bool) async throws {
        let body = #"<p><img src="a.png">甲說：「看<img src="b.png">這。」<img src="c.png"></p>"#
        let laid = try await layout(body, loadsPictures: loads) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]))]
        }
        // Whether the pictures load, the client is asked the same: from 甲 to 」.
        #expect(laid.offered == [BrowserParagraph(sourceRange: NSRange(location: 1, length: 9),
                                                  text: "甲說：「看\u{FFFC}這。」", tag: "p")])
        #expect(laid.diagnostics.allSatisfy { !$0.message.hasPrefix("paragraphSegmenter") })
        let text = laid.sourceText as NSString
        let first = try #require(laid.text(at: text.range(of: "甲").location))
        let second = try #require(laid.text(at: text.range(of: "看").location))
        #expect(second.rect.rawValue.minY > first.rect.rawValue.maxY - 0.5)
        let images = BrowserLayoutTestSupport.allImageFragments(laid.pages)
        guard loads else {
            #expect(images.isEmpty)
            return
        }
        #expect(images.map(\.sourceRange.location) == [0, 6, 10])
        func line(of image: ImageFragment) -> CGFloat { image.rect.rawValue.midY }
        #expect(line(of: images[0]) < first.rect.rawValue.maxY && line(of: images[0]) > first.rect.rawValue.minY)
        #expect(line(of: images[1]) < second.rect.rawValue.maxY && line(of: images[1]) > second.rect.rawValue.minY)
        #expect(line(of: images[2]) < second.rect.rawValue.maxY && line(of: images[2]) > second.rect.rawValue.minY)
    }

    @Test("what lies past the text at either end changes nothing the client is asked, loaded or not",
          arguments: [true, false])
    func edgesPastTheTextAreTheSameLoadedOrNot(loads: Bool) async throws {
        // A ruby over a picture leaves no ruby when the picture is missing; a space before a
        // missing picture at a paragraph's end is dropped.
        let body = #"<p><ruby><img src="a.png"><rt>注</rt></ruby>甲說：「好。」</p><p><b>乙說：「是。」</b> <img src="b.png"></p>"#
        let laid = try await layout(body, loadsPictures: loads) { paragraphs in
            paragraphs.indices.map {
                BrowserParagraphSegmentation(paragraph: $0, pieces: cut(paragraphs[$0], before: ["「"]))
            }
        }
        let text = laid.sourceText as NSString
        #expect(laid.offered.map(\.text) == ["甲說：「好。」", "乙說：「是。」"])
        #expect(laid.offered.map(\.sourceRange.location) == [text.range(of: "甲").location, text.range(of: "乙").location])
        #expect(laid.diagnostics.allSatisfy { !$0.message.hasPrefix("paragraphSegmenter") })
        #expect(BrowserLayoutTestSupport.allImageFragments(laid.pages).count == (loads ? 2 : 0))
    }

    @Test("a picture the client added goes with the character before it")
    func addedPictureFollowsTheCharacterBeforeIt() async throws {
        let body = #"<p>甲說：<img data-added-content src="x.png">「好。」<img data-added-content src="y.png"></p>"#
        let laid = try await layout(body, loadsPictures: true) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]))]
        }
        #expect(laid.sourceText == "甲說：「好。」")
        let text = laid.sourceText as NSString
        let narration = try #require(laid.text(at: 0))
        let speech = try #require(laid.text(at: text.range(of: "好").location))
        let images = BrowserLayoutTestSupport.allImageFragments(laid.pages)
        #expect(images.count == 2)
        #expect(images.map(\.sourceRange) == [NSRange(location: 3, length: 0), NSRange(location: 7, length: 0)])
        let ends = images.map { $0.rect.rawValue.midY }
        #expect(ends[0] > narration.rect.rawValue.minY && ends[0] < narration.rect.rawValue.maxY)
        #expect(ends[1] > speech.rect.rawValue.minY && ends[1] < speech.rect.rawValue.maxY)
    }

    @Test("a ruby stays whole in its piece and its reading keeps its size against the restyled base")
    func rubyGoesWithItsPieceRestyled() async throws {
        let body = "<p>甲說：「<ruby>漢字<rt>かんじ</rt></ruby>好。」</p>"
        let whole = try await layout(body, segment: nil)
        let laid = try await layout(body) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                BrowserParagraphPiece(sourceRange: range,
                                      textDeclarations: index == 1 ? "color: #ff0000; font-size: 34px" : "")
            })]
        }
        #expect(laid.offered.map(\.text) == ["甲說：「漢字好。」"])
        #expect(laid.sourceText == whole.sourceText)
        func reading(_ laid: Laid) -> TextFragment? { laid.texts.first(where: isReading) }
        let base = try #require(laid.texts.first { NSLocationInRange(4, $0.sourceRange) && !isReading($0) })
        let wholeReading = try #require(reading(whole))
        let splitReading = try #require(reading(laid))
        #expect(base.font.pointSize == 34)
        #expect(abs(splitReading.font.pointSize - 2 * wholeReading.font.pointSize) < 0.01)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        for fragment in [base, splitReading] {
            fragment.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            #expect(red == 1 && green == 0 && blue == 0)
        }
        let narration = try #require(laid.text(at: 0))
        #expect(base.rect.rawValue.minY > narration.rect.rawValue.maxY - 0.5)
    }

    @Test("a ruby's reading keeps its size against its own base, which may be sized apart from the ruby")
    func readingScalesWithItsOwnBase() async throws {
        let body = #"<p>甲說：「<ruby><span style="font-size: 34px">漢</span><rt style="font-size: 8.5px">かん</rt></ruby>好。」</p>"#
        let whole = try await layout(body, segment: nil)
        let laid = try await layout(body) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                BrowserParagraphPiece(sourceRange: range, textDeclarations: index == 1 ? "font-size: 34px" : "")
            })]
        }
        let wholeReading = try #require(whole.texts.first(where: isReading))
        let splitReading = try #require(laid.texts.first(where: isReading))
        #expect(abs(wholeReading.font.pointSize - 8.5) < 0.01)
        #expect(abs(splitReading.font.pointSize - wholeReading.font.pointSize) < 0.01)
    }

    @Test("an edge inside a ruby's base leaves the paragraph whole and says so")
    func edgeInsideARubyIsRefused() async throws {
        let laid = try await layout("<p>甲說<ruby>漢字<rt>かんじ</rt></ruby>好。</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["字"]))]
        }
        #expect(laid.diagnostics.contains { $0.message.contains("cuts a ruby in two") })
        let bases = laid.texts.filter { !isReading($0) }
        #expect(Set(bases.map { $0.rect.rawValue.maxY.rounded() }).count == 1)
    }

    @Test("a hidden range over a picture or a ruby's base leaves it shown and says so")
    func hiddenUnitsStayShown() async throws {
        let body = #"<p>「<ruby>漢<rt>かん</rt></ruby><img src="a.png">」</p>"#
        let laid = try await layout(body, loadsPictures: true) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: [BrowserParagraphPiece(sourceRange: paragraphs[0].sourceRange)],
                                          hiddenRanges: [paragraphs[0].sourceRange])]
        }
        #expect(laid.diagnostics.contains { $0.message.contains("hides a picture or a ruby") })
        let list = try #require(laid.lists.first)
        // The quotation marks take no width; the ruby's base and the picture keep theirs.
        #expect(list.selectionRects(for: NSRange(location: 0, length: 1)).allSatisfy { $0.width <= 1 })
        #expect(list.selectionRects(for: NSRange(location: 1, length: 1)).contains { $0.width > 10 })
        #expect(BrowserLayoutTestSupport.allImageFragments(laid.pages).count == 1)
    }

    @Test("a piece that shrinks to fit is as wide as its text, and auto margins place it")
    func bubbleShrinksAndAutoMarginsPlaceIt() async throws {
        let laid = try await layout("<p>他說：「好。」</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                index == 0 ? BrowserParagraphPiece(sourceRange: range) : BrowserParagraphPiece(
                    sourceRange: range, boxDeclarations: "margin-left: auto; margin-right: 10px; padding: 4px 8px",
                    shrinksToFit: true, decoration: BrowserHostDecoration("bubble"))
            })]
        }
        let fill = try #require(laid.decoratedFills.first)
        #expect(laid.decoratedFills.count == 1)
        #expect(fill.hostDecoration?.value as? String == "bubble")
        #expect(fill.fragmentPosition == .single)
        // The body's content box is 8...292; the bubble ends 10 before it.
        #expect(abs(fill.rect.rawValue.maxX - 282) < 0.5)
        let quote = try #require(laid.text(at: 3))
        #expect(abs(quote.rect.rawValue.minX - (fill.rect.rawValue.minX + 8)) < 0.5)
        #expect(fill.rect.rawValue.width < 120)
        #expect(quote.rect.rawValue.minY >= fill.rect.rawValue.minY + 4 - 0.5)
    }

    @Test("hidden characters take no width and keep their offsets, with or without text styling",
          arguments: [false, true])
    func hiddenCharactersTakeNoWidth(styling: Bool) async throws {
        let laid = try await layout("<p>「好」</p>", styling: styling) { paragraphs in
            [BrowserParagraphSegmentation(
                paragraph: 0, pieces: [BrowserParagraphPiece(sourceRange: paragraphs[0].sourceRange)],
                hiddenRanges: [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)])]
        }
        #expect(laid.sourceText == "「好」")
        let list = try #require(laid.lists.first)
        let good = try #require(list.selectionRects(for: NSRange(location: 1, length: 1)).first)
        #expect(abs(good.minX - 8) < 0.5)
        // A selection rect is at least 1 wide (`BrowserTextGeometry.rects`).
        let opening = list.selectionRects(for: NSRange(location: 0, length: 1))
        #expect(!opening.isEmpty && opening.allSatisfy { $0.width <= 1 })
        let closing = list.selectionRects(for: NSRange(location: 2, length: 1))
        #expect(!closing.isEmpty && closing.allSatisfy { $0.width <= 1 })
    }

    @Test("a piece's text declarations restyle its text, with or without text styling", arguments: [false, true])
    func textDeclarationsRestyle(styling: Bool) async throws {
        let laid = try await layout("<p>旁白。「對白。」</p>", styling: styling) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                BrowserParagraphPiece(sourceRange: range,
                                      textDeclarations: index == 1 ? "color: #ff0000; font-size: 20px" : "")
            })]
        }
        let narration = try #require(laid.text(at: 0))
        let dialogue = try #require(laid.text(at: 4))
        #expect(narration.font.pointSize == 17)
        #expect(dialogue.font.pointSize == 20)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        dialogue.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(red == 1 && green == 0 && blue == 0)
        narration.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(red == 0)
    }

    @Test("a piece across a page break carries its decoration on every page, drawn through the callback")
    func decorationOnEverySlice() async throws {
        let long = String(repeating: "很長很長的一句話，", count: 40)
        let laid = try await layout("<p>他說：「\(long)」</p>", height: 200) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                BrowserParagraphPiece(sourceRange: range, boxDeclarations: index == 1 ? "padding: 6px" : "",
                                      decoration: index == 1 ? BrowserHostDecoration("bubble") : nil)
            })]
        }
        let positions = laid.decoratedFills.map(\.fragmentPosition)
        #expect(positions.count >= 2)
        #expect(positions.first == .first)
        #expect(positions.last == .last)
        #expect(positions.dropFirst().dropLast().allSatisfy { $0 == .middle })
        var drawn: [BlockDecorationFragmentPosition] = []
        let context = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for list in laid.lists {
            list.draw(in: context, hostDecoration: { item, _ in drawn.append(item.fragmentPosition) })
        }
        #expect(drawn == positions)
    }

    @Test("a space at a piece's start collapses, as at any line's start, and stays in the text")
    func spaceAtPieceStartCollapses() async throws {
        let body = "<p>He said, \"Hello there.\" Then he left.</p>"
        let whole = try await layout(body, segment: nil)
        let split = try await layout(body) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["\"Hello", " Then"]))]
        }
        #expect(split.sourceText == whole.sourceText)
        let then = (split.sourceText as NSString).range(of: "Then")
        let list = try #require(split.lists.first)
        let letter = try #require(list.selectionRects(for: NSRange(location: then.location, length: 1)).first)
        #expect(abs(letter.minX - 8) < 0.5)
    }

    @Test("a paragraph answered twice keeps the first answer and says so")
    func secondAnswerIsRefused() async throws {
        let laid = try await layout("<p>他說：「好的。」</p>") { paragraphs in
            let split = BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]))
            return [split, split]
        }
        #expect(laid.texts.contains { NSLocationInRange(3, $0.sourceRange) })
        #expect(laid.texts.contains { NSLocationInRange(0, $0.sourceRange) })
        #expect(laid.diagnostics.contains { $0.message.contains("answered a paragraph twice") })
    }

    @Test("a split paragraph keeps its own background across its pieces and pages")
    func paragraphBackgroundSpansItsPieces() async throws {
        let long = String(repeating: "很長很長的一句話，", count: 30)
        let laid = try await layout("<p style=\"background-color: #EEEEEE\">他說：「\(long)」然後走了。</p>",
                                    height: 200) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「", "然後"]) { index, range in
                BrowserParagraphPiece(sourceRange: range, decoration: index == 1 ? BrowserHostDecoration("bubble") : nil)
            })]
        }
        let backgrounds = laid.pages.enumerated().compactMap { index, page -> (Int, FillFragment)? in
            page.fragments.compactMap { fragment -> FillFragment? in
                guard case .fill(let fill) = fragment, fill.hostDecoration == nil, fill.color != .clear else { return nil }
                return fill
            }.first.map { (index, $0) }
        }
        // The paragraph's background on every page it is on, down to its last line.
        #expect(backgrounds.map(\.0) == Array(laid.pages.indices))
        let lastPage = try #require(laid.pages.indices.last)
        let lastLine = try #require(laid.texts.filter { NSLocationInRange(laid.sourceText.utf16.count - 2, $0.sourceRange) }.last)
        let lastBackground = try #require(backgrounds.last?.1)
        #expect(lastBackground.rect.rawValue.maxY >= lastLine.rect.rawValue.maxY - 0.5)
        #expect(backgrounds.last?.0 == lastPage)
    }

    @Test("a split paragraph is still one paragraph to selection and speech")
    func splitParagraphIsOneParagraph() throws {
        let document = try scrollDocumentLayout("<p>他說：「好的。」然後走了。</p><p>第二段。</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「", "然後"]))]
        }
        let text = try document.makeDocument().sourceText as NSString
        #expect(document.paragraphRanges == [NSRange(location: 0, length: text.range(of: "第二段").location),
                                             text.range(of: "第二段。")],
                "\(document.paragraphRanges) in \(text.debugDescription)")
    }

    @Test("a piece's end alignment follows the paragraph's direction")
    func endAlignmentFollowsDirection() async throws {
        let laid = try await layout("<p dir=\"rtl\">שלום</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: [BrowserParagraphPiece(
                sourceRange: paragraphs[0].sourceRange, boxDeclarations: "text-align: end")])]
        }
        let line = try #require(laid.texts.first)
        #expect(abs(line.rect.rawValue.minX - 8) < 0.5)
    }

    @Test("the reader's paragraph spacing follows a split paragraph once, and no piece holds it")
    func paragraphSpacingOnce() async throws {
        let body = "<p style=\"margin: 0\">他說：「好的。」然後走了。</p><p style=\"margin: 0\">第二段。</p>"
        let whole = try await layout(body, paragraphSpacing: 20, segment: nil)
        let split = try await layout(body, paragraphSpacing: 20) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「", "然後"]) { index, range in
                BrowserParagraphPiece(sourceRange: range, decoration: index == 1 ? BrowserHostDecoration("bubble") : nil)
            })]
        }
        func top(_ laid: Laid, _ text: String) throws -> CGFloat {
            let location = (laid.sourceText as NSString).range(of: text).location
            return try #require(laid.text(at: location)).rect.rawValue.minY
        }
        // One line, then the spacing: the whole paragraph's line height.
        let line = try top(whole, "第二段") - top(whole, "他說") - 20
        #expect(abs(try top(split, "「好") - top(split, "他說") - line) < 0.5)
        #expect(abs(try top(split, "然後") - top(split, "「好") - line) < 0.5)
        #expect(abs(try top(split, "第二段") - top(split, "然後") - line - 20) < 0.5)
        let bubble = try #require(split.pages.flatMap(\.fragments).compactMap { fragment -> FillFragment? in
            guard case .fill(let fill) = fragment, fill.hostDecoration != nil else { return nil }
            return fill
        }.first)
        #expect(abs(bubble.rect.rawValue.height - line) < 0.5)
    }

    @Test("a hidden character's font grows no line")
    func hiddenCharacterGrowsNoLine() async throws {
        func laid(_ quote: String) async throws -> Laid {
            try await layout("<p style=\"margin: 0\">他說：\(quote)好。」</p><p style=\"margin: 0\">第二段。</p>") { paragraphs in
                let text = paragraphs[0].text as NSString
                let start = paragraphs[0].sourceRange.location
                return [BrowserParagraphSegmentation(
                    paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]),
                    hiddenRanges: [NSRange(location: start + text.range(of: "「").location, length: 1),
                                   NSRange(location: start + text.range(of: "」").location, length: 1)])]
            }
        }
        let plain = try await laid("「")
        let large = try await laid("<span style=\"font-size: 60px; line-height: 80px\">「</span>")
        func top(_ laid: Laid) throws -> CGFloat {
            try #require(laid.text(at: (laid.sourceText as NSString).range(of: "第二段").location)).rect.rawValue.minY
        }
        #expect(abs(try top(large) - top(plain)) < 0.5)
    }

    @Test("pieces that cut a character as the reader sees it leave the paragraph whole and say so")
    func cutInsideAClusterIsRefused() async throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let laid = try await layout("<p>\(family)說好。</p>") { paragraphs in
            let start = paragraphs[0].sourceRange.location
            // Between the first person's surrogate pair and the joiner: no surrogate is cut.
            return [BrowserParagraphSegmentation(paragraph: 0, pieces: [
                BrowserParagraphPiece(sourceRange: NSRange(location: start, length: 2)),
                BrowserParagraphPiece(sourceRange: NSRange(location: start + 2, length: paragraphs[0].sourceRange.length - 2))
            ])]
        }
        #expect(laid.diagnostics.contains { $0.message.contains("cuts a character in two") })
        #expect(Set(laid.texts.map { $0.rect.rawValue.minY.rounded() }).count == 1)
    }

    @Test("what a client paints past the last box is part of the scroll content")
    func inkOutsetReachesContentHeight() throws {
        let document = try scrollDocument("<p style=\"margin: 0\">「好。」</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: [BrowserParagraphPiece(
                sourceRange: paragraphs[0].sourceRange, decoration: BrowserHostDecoration("bubble", inkOutset: 30))])]
        }
        let fill = try #require(document.displayList.items.compactMap { item -> DisplayFillItem? in
            guard case .fill(let fill) = item, fill.hostDecoration != nil else { return nil }
            return fill
        }.first)
        #expect(document.contentHeight >= fill.inkRect.maxY - 0.5)
    }

    @Test("pieces that do not cover the paragraph leave it whole and say so")
    func badPiecesLeaveTheParagraph() async throws {
        let body = "<p>甲說：「你好。」</p>"
        let whole = try await layout(body, segment: nil)
        let laid = try await layout(body) { paragraphs in
            let range = paragraphs[0].sourceRange
            return [BrowserParagraphSegmentation(paragraph: 0, pieces: [
                BrowserParagraphPiece(sourceRange: NSRange(location: range.location, length: 2)),
                BrowserParagraphPiece(sourceRange: NSRange(location: range.location + 3, length: range.length - 3)),
            ])]
        }
        #expect(laid.diagnostics.contains { $0.message.contains("paragraphSegmenter") })
        #expect(laid.texts.map(\.baselineY) == whole.texts.map(\.baselineY))
    }

    @Test("a hidden character draws nothing, paged and in scroll", arguments: [false, true])
    func hiddenCharactersDrawNothing(styling: Bool) async throws {
        let hidden = try await layout("<p>「好」</p>", styling: styling, segment: hidingQuotes)
        let plain = try await layout("<p>好</p>", styling: styling, segment: nil)
        let hiddenList = try #require(hidden.lists.first)
        let plainList = try #require(plain.lists.first)
        #expect(pixels(hiddenList) == pixels(plainList))
        let rect = CGRect(x: 0, y: 0, width: 300, height: 60)
        let hiddenScroll = try scrollDocument("<p>「好」</p>", styling: styling, segment: hidingQuotes)
        let plainScroll = try scrollDocument("<p>好</p>", styling: styling, segment: nil)
        #expect(pixels(hiddenScroll.items(in: rect)) == pixels(plainScroll.items(in: rect)))
        #expect(pixels(hiddenScroll.items(in: rect)) == pixels(plainList))
    }

    @Test("a bubble that shrinks to fit keeps its one line under CJK typography and the reader's styling")
    func shrinkHoldsUnderTypographyAndStyling() async throws {
        // The reader's styling sets the speech larger than the run's own style says.
        let enlarge: (NSMutableAttributedString) -> Void = { attributed in
            let text = attributed.string as NSString
            let open = text.range(of: "「")
            let close = text.range(of: "」")
            guard open.location != NSNotFound, close.location != NSNotFound else { return }
            attributed.addAttribute(.font, value: UIFont(name: "PingFangSC-Regular", size: 22) as Any,
                                    range: NSRange(location: open.location, length: NSMaxRange(close) - open.location))
        }
        let laid = try await layout("<p>他說：「好的，我知道了。」</p>", styling: true, transform: enlarge,
                                    cjk: .traditional) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                index == 0 ? BrowserParagraphPiece(sourceRange: range) : BrowserParagraphPiece(
                    sourceRange: range, boxDeclarations: "padding: 4px 8px; margin-right: auto",
                    shrinksToFit: true, decoration: BrowserHostDecoration("bubble"))
            }, hiddenRanges: {
                let text = paragraphs[0].text as NSString
                return [text.range(of: "「"), text.range(of: "」")].map {
                    NSRange(location: paragraphs[0].sourceRange.location + $0.location, length: 1)
                }
            }())]
        }
        let fill = try #require(laid.decoratedFills.first)
        let speech = laid.texts.filter { $0.sourceRange.location >= 3 }
        #expect(Set(speech.map(\.baselineY)).count == 1)
        let left = try #require(speech.map(\.rect.rawValue.minX).min())
        let right = try #require(speech.map(\.rect.rawValue.maxX).max())
        #expect(abs(left - (fill.rect.rawValue.minX + 8)) < 0.5)
        #expect(abs(right - (fill.rect.rawValue.maxX - 8)) < 1)
    }

    @Test("a bubble with a ruby is measured in the reader's styling, as its line is shaped")
    func shrinkMeasuresARubyInTheReadersStyling() async throws {
        let enlarge: (NSMutableAttributedString) -> Void = { attributed in
            let text = attributed.string as NSString
            let open = text.range(of: "「")
            let close = text.range(of: "」")
            guard open.location != NSNotFound, close.location != NSNotFound else { return }
            attributed.addAttribute(.font, value: UIFont(name: "PingFangSC-Regular", size: 22) as Any,
                                    range: NSRange(location: open.location, length: NSMaxRange(close) - open.location))
        }
        let laid = try await layout("<p>他說：「<ruby>漢字<rt>かんじ</rt></ruby>好的。」</p>", styling: true,
                                    transform: enlarge) { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: cut(paragraphs[0], before: ["「"]) { index, range in
                index == 0 ? BrowserParagraphPiece(sourceRange: range) : BrowserParagraphPiece(
                    sourceRange: range, boxDeclarations: "padding: 4px 8px; margin-right: auto",
                    shrinksToFit: true, decoration: BrowserHostDecoration("bubble"))
            })]
        }
        let fill = try #require(laid.decoratedFills.first)
        let speech = laid.texts.filter { $0.sourceRange.location >= 3 && !isReading($0) }
        #expect(Set(speech.map(\.baselineY)).count == 1, "\(speech.map { ($0.sourceRange, $0.baselineY) })")
        let right = try #require(speech.map(\.rect.rawValue.maxX).max())
        #expect(right <= fill.rect.rawValue.maxX - 8 + 1)
    }

    @Test("a bubble narrower than its text wraps inside its max-width")
    func shrinkWrapsInsideMaxWidth() async throws {
        let laid = try await layout("<p>「這是一句很長很長的對白，要分成好幾行才放得下。」</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: [BrowserParagraphPiece(
                sourceRange: paragraphs[0].sourceRange, boxDeclarations: "max-width: 100px; padding: 0 8px",
                shrinksToFit: true, decoration: BrowserHostDecoration("bubble"))])]
        }
        let fill = try #require(laid.decoratedFills.first)
        #expect(abs(fill.rect.rawValue.width - 116) < 0.5)
        #expect(Set(laid.texts.map(\.baselineY)).count > 1)
        #expect(laid.texts.allSatisfy { $0.rect.rawValue.maxX <= fill.rect.rawValue.maxX - 8 + 0.5 })
    }

    @Test("a scroll tile the decoration's ink reaches holds its fill")
    func inkOutsetReachesTiles() throws {
        let document = try scrollDocument("<p>「好。」</p>") { paragraphs in
            [BrowserParagraphSegmentation(paragraph: 0, pieces: [BrowserParagraphPiece(
                sourceRange: paragraphs[0].sourceRange, boxDeclarations: "margin-top: 60px",
                decoration: BrowserHostDecoration("bubble", inkOutset: 30))])]
        }
        func fills(_ rect: CGRect) -> [DisplayFillItem] {
            document.items(in: rect).items.compactMap { item in
                guard case .fill(let fill) = item, fill.hostDecoration != nil else { return nil }
                return fill
            }
        }
        let whole = try #require(fills(CGRect(x: 0, y: 0, width: 300, height: 400)).first)
        let top = whole.rect.rawValue.minY
        #expect(fills(CGRect(x: 0, y: top - 20, width: 300, height: 10)).count == 1)
        #expect(fills(CGRect(x: 0, y: top - 45, width: 300, height: 10)).isEmpty)
    }

    @Test("vertical writing offers nothing")
    func verticalOffersNothing() async throws {
        var asked = false
        _ = try await layout("<p>甲說：「你好。」</p>", writingMode: .verticalRTL) { _ in
            asked = true
            return []
        }
        #expect(!asked)
    }
}
