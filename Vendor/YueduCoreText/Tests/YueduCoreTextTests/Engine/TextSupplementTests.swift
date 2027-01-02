import Testing
import UIKit
@testable import YueduCoreText

/// `BrowserLayoutConfig.textSupplements`: the client lays out text of its own with the units of
/// a chapter's text, a translation under each paragraph say, and the chapter's text and every
/// offset into it stay as written.
@Suite("Text laid out with the chapter's units")
@MainActor
struct TextSupplementTests {
    private struct Laid {
        let pages: [PageFragments]
        let sourceText: String
        let units: [BrowserTextUnit]
        let paragraphRanges: [NSRange]
        var texts: [TextFragment] { BrowserLayoutTestSupport.allTextFragments(pages) }
        /// The added text's fragments, in order.
        var added: [TextFragment] { texts.filter(\.isAddedContent) }
        var fills: [FillFragment] {
            var result: [FillFragment] = []
            func walk(_ fragments: [Fragment]) {
                for fragment in fragments {
                    switch fragment {
                    case .fill(let fill): result.append(fill)
                    case .group(let children): walk(children)
                    default: break
                    }
                }
            }
            pages.forEach { walk($0.fragments) }
            return result
        }
        /// The first drawn fragment of `text`: a replaced unit's first character, kept with no
        /// width, is not drawn.
        func first(_ text: String) -> TextFragment? {
            let range = (sourceText as NSString).range(of: text)
            return texts.first {
                NSLocationInRange(range.location, $0.sourceRange) && $0.rect.width > 0.5 && $0.rect.height > 0.5
            }
        }
    }

    private func layout(_ body: String, css: String = "", height: CGFloat = 600, paragraphSpacing: CGFloat = 0,
                        writingMode: ReaderWritingMode = .horizontal,
                        segment: (([BrowserParagraph]) -> [BrowserParagraphSegmentation])? = nil,
                        supply: (([BrowserTextUnit]) -> [BrowserTextSupplement])?) async throws -> Laid {
        var config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: height, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.paragraphSpacing = paragraphSpacing
        config.writingMode = writingMode
        config.paragraphSegmenter = segment
        var offered: [BrowserTextUnit] = []
        if let supply {
            config.textSupplements = { units in
                offered = units
                return supply(units)
            }
        }
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 10), color: .gray)
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } p, ul, ol, li, h1 { margin: 0; } " + css]),
            configuration: config, imageLoader: { _ in image })
        let session = try doc.makePageSession()
        try await session.finish()
        let continuous = try doc.prepareContinuous()
        #expect(offered == continuous.textUnits)
        return Laid(pages: session.completedPages, sourceText: session.sourceText, units: continuous.textUnits,
                    paragraphRanges: continuous.paragraphRanges)
    }

    @Test("every block that draws text has its units, a line a break ends each")
    func unitsCoverEveryTextBlock() async throws {
        let laid = try await layout("""
            <h1>標題</h1><p>第一段。</p><p>一行<br/>二行</p><ul><li>項目</li></ul>\
            <table><tr><td>格子</td></tr></table>\
            <div><span style="display: inline-block"><p>甲段</p><p>乙段</p></span></div>\
            <p class="dc">Once upon a time</p><p><img src="a.png"/></p><p>最後。</p>
            """, css: ".dc::first-letter { float: left; font-size: 3em; }", supply: { _ in [] })
        #expect(laid.units.map(\.text) == ["標題", "第一段。", "一行", "二行", "項目", "格子", "甲段", "乙段",
                                           "Once upon a time", "最後。"], "\(laid.units.map(\.text))")
        #expect(laid.units.map(\.tag) == ["h1", "p", "p", "p", "li", "td", "p", "p", "p", "p"])
        for unit in laid.units {
            #expect((laid.sourceText as NSString).substring(with: unit.sourceRange) == unit.text)
        }
    }

    @Test("each piece of a split paragraph is a unit, with the piece's decoration")
    func piecesAreUnits() async throws {
        let bubble = BrowserHostDecoration("bubble")
        let laid = try await layout("<p>他說：「好的。」然後走了。</p>", segment: { paragraphs in
            let text = paragraphs[0].text as NSString
            let quote = text.range(of: "「好的。」")
            let start = paragraphs[0].sourceRange.location
            return [BrowserParagraphSegmentation(paragraph: 0, pieces: [
                BrowserParagraphPiece(sourceRange: NSRange(location: start, length: quote.location)),
                BrowserParagraphPiece(sourceRange: NSRange(location: start + quote.location, length: quote.length),
                                      decoration: bubble),
                BrowserParagraphPiece(sourceRange: NSRange(location: start + NSMaxRange(quote),
                                                           length: text.length - NSMaxRange(quote))),
            ])]
        }, supply: { _ in [] })
        #expect(laid.units.map(\.text) == ["他說：", "「好的。」", "然後走了。"])
        #expect(laid.units.map { $0.decoration == bubble } == [false, true, false])
    }

    @Test("text added after a unit is laid out under it, and the chapter's text is unchanged")
    func addedTextFollowsItsUnit() async throws {
        let body = "<p>第一段。</p><p>第二段。</p>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in
            [BrowserTextSupplement(unit: 0, text: "The first paragraph.", placement: .after)]
        }
        #expect(laid.sourceText == plain.sourceText)
        #expect(laid.paragraphRanges == plain.paragraphRanges)
        #expect(laid.units == plain.units)
        #expect(plain.added.isEmpty)
        let added = try #require(laid.added.first)
        #expect(added.renderedTextOverride == "The first paragraph.")
        #expect(added.sourceRange == NSRange(location: NSMaxRange(plain.units[0].sourceRange), length: 0))
        let first = try #require(laid.first("第一段"))
        let second = try #require(laid.first("第二段"))
        #expect(added.rect.minY >= first.rect.maxY - 0.5 && second.rect.minY >= added.rect.maxY - 0.5,
                "\(first.rect) \(added.rect) \(second.rect)")
        let plainSecond = try #require(plain.first("第二段"))
        #expect(second.rect.minY > plainSecond.rect.minY + 10)
    }

    @Test("each line a break ends takes its own addition under it")
    func linesTakeTheirOwnAdditions() async throws {
        let laid = try await layout("<p>一行<br/>二行</p><p>後。</p>") { units in
            units.indices.prefix(2).map { BrowserTextSupplement(unit: $0, text: "Line \($0 + 1)", placement: .after) }
        }
        let lines = ["一行", "二行", "後"].compactMap { laid.first($0)?.rect }
        let added = laid.added.map(\.rect)
        try #require(lines.count == 3 && added.count == 2)
        // Each right under its line, no empty line between.
        #expect(abs(added[0].minY - lines[0].maxY) < 1 && abs(lines[1].minY - added[0].maxY) < 1
                && abs(added[1].minY - lines[1].maxY) < 1 && abs(lines[2].minY - added[1].maxY) < 1,
                "\(lines) \(added)")
    }

    @Test("a box with one line replaced and text added after another keeps each in its look")
    func replacedAndAddedLinesInOneBox() async throws {
        let body = "<p>甲<b>乙</b>丙<br/>丁<b>戊</b></p><p>後。</p>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in
            [BrowserTextSupplement(unit: 0, text: "First line.", placement: .replace),
             BrowserTextSupplement(unit: 1, text: "Second line.", placement: .after)]
        }
        #expect(laid.sourceText == plain.sourceText)
        #expect(laid.first("甲") == nil && laid.first("丁") != nil)
        let added = laid.added
        try #require(added.count == 2, "\(added.map(\.renderedTextOverride))")
        #expect(added.map(\.renderedTextOverride) == ["First line.", "Second line."])
        let line = try #require(laid.first("丁")?.rect)
        let after = try #require(laid.first("後")?.rect)
        #expect(added[0].rect.maxY <= line.minY + 0.5 && abs(added[1].rect.minY - line.maxY) < 1
                && after.minY >= added[1].rect.maxY - 0.5, "\(added.map(\.rect)) \(line) \(after)")
    }

    @Test("without additions the pages are as they were")
    func noAdditionsNoChange() async throws {
        let body = "<p>第一段。</p><p>一行<br/>二行</p><ul><li>項目</li></ul><pre>甲\n乙</pre>"
        let plain = try await layout(body, supply: nil)
        let laid = try await layout(body) { _ in [] }
        #expect(plain.units.isEmpty, "nothing offered without a supplier")
        #expect(!laid.units.isEmpty)
        #expect(laid.texts.map(\.rect) == plain.texts.map(\.rect))
    }

    @Test("a list item keeps its marker beside its own text")
    func listItemKeepsItsMarker() async throws {
        let body = "<ol><li>項目</li></ol>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in [BrowserTextSupplement(unit: 0, text: "Item", placement: .after)] }
        let plainMarker = try #require(plain.texts.first { $0.sourceRange.length == 0 })
        let marker = try #require(laid.texts.first { $0.sourceRange.length == 0 && $0.renderedTextOverride != "Item" })
        #expect(abs(marker.rect.minY - plainMarker.rect.minY) < 0.5, "\(marker.rect) vs \(plainMarker.rect)")
    }

    @Test("the reader's paragraph spacing follows the addition, not the unit")
    func spacingFollowsTheAddition() async throws {
        let laid = try await layout("<p>第一段。</p><p>第二段。</p>", css: "p { line-height: 20px; }",
                                    paragraphSpacing: 30) { _ in
            [BrowserTextSupplement(unit: 0, text: "First.", placement: .after)]
        }
        let first = try #require(laid.first("第一段"))
        let added = try #require(laid.added.first)
        let second = try #require(laid.first("第二段"))
        #expect(abs(added.rect.minY - first.rect.maxY) < 1, "\(first.rect) \(added.rect)")
        #expect(abs(second.rect.minY - added.rect.maxY - 30) < 1, "\(added.rect) \(second.rect)")
    }

    @Test("text in place of a unit stands where the unit ends, and the book's text is not drawn")
    func replacedUnitIsNotDrawn() async throws {
        let body = "<p>第一段<ruby>漢<rt>かん</rt></ruby>字。</p><p>第二段。</p>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in
            [BrowserTextSupplement(unit: 0, text: "The first.", placement: .replace)]
        }
        #expect(laid.sourceText == plain.sourceText)
        #expect(laid.paragraphRanges == plain.paragraphRanges)
        #expect(laid.first("第一段") == nil)
        // Every character of the unit stays, with no width.
        let unit = plain.units[0].sourceRange
        let kept = laid.texts.filter { $0.sourceRange.length > 0 && $0.sourceRange.location < NSMaxRange(unit) }
        let covered = Set(kept.flatMap { $0.sourceRange.location..<NSMaxRange($0.sourceRange) })
        #expect(covered == Set(unit.location..<NSMaxRange(unit)), "\(kept.map(\.sourceRange))")
        #expect(kept.allSatisfy { $0.rect.width < 0.5 }, "\(kept.map(\.rect))")
        let added = try #require(laid.added.first)
        #expect(added.renderedTextOverride == "The first.")
        #expect(added.sourceRange == NSRange(location: NSMaxRange(unit), length: 0))
        let second = try #require(laid.first("第二段"))
        #expect(second.rect.minY >= added.rect.maxY - 0.5)
        // The kept characters are where a scroll position reads the text from: drawn items
        // mapped one to one to the source, on the translation's first line.
        let items = DisplayListBuilder.build(for: laid.pages[0], sourceText: laid.sourceText).items
        let texts = items.compactMap { item -> DisplayTextItem? in
            if case .text(let text) = item { return text }
            return nil
        }
        let place = try #require(texts.first { $0.sourceRange.length > 0 }, "no item with source")
        #expect(place.sourceRange.location == unit.location)
        if case .linear = place.sourceMapping {} else { Issue.record("mapped \(place.sourceMapping)") }
        let firstAdded = try #require(texts.first { $0.sourceRange == added.sourceRange })
        #expect(abs(place.baselineY - firstAdded.baselineY) < 0.5, "\(place.baselineY) vs \(firstAdded.baselineY)")
    }

    @Test("a place in a unit or its added text scrolls back to the unit, in either scroll document",
          arguments: [BrowserTextSupplement.Placement.after, .replace])
    func placeInUnitOrItsTextScrollsBackToIt(placement: BrowserTextSupplement.Placement) async throws {
        let long = Array(repeating: "The first paragraph, translated.", count: 4).joined(separator: " ")
        var config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: 600, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.textSupplements = { _ in [BrowserTextSupplement(unit: 0, text: long, placement: placement)] }
        // The next paragraph starts below the text's end: a place read off the text's last
        // line that went to the next paragraph would land past it.
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body><p>甲乙丙丁戊己庚辛。</p><p>第二段。</p></body></html>",
                                         cssTexts: ["body { margin: 0; } p { margin: 0; } p + p { margin-top: 40px; }"]),
            configuration: config)
        // The vertical reader's whole document and the horizontal reader's viewport.
        let whole = try doc.prepareContinuous().makeDocument()
        let session = try doc.makeViewportSession()
        let viewport = try session.layout(in: CGRect(x: 0, y: 0, width: 300, height: 100_000))
        let source = whole.sourceText as NSString
        let unit = NSRange(location: source.range(of: "甲").location, length: source.range(of: "辛。").location + 2)
        let lookups: [(String, BrowserScrollDocument, (Int) -> CGFloat, (CGFloat) -> Int)] = [
            ("whole", whole, { whole.documentY(forCharOffset: $0) }, { whole.charOffset(atDocumentY: $0) }),
            ("viewport", viewport, { session.documentY(for: $0) }, { session.sourceOffset(at: $0) }),
        ]
        for (name, document, documentY, sourceOffset) in lookups {
            let texts = document.displayList.items.compactMap { item -> DisplayTextItem? in
                if case .text(let text) = item { return text }
                return nil
            }
            let added = texts.filter(\.isAddedContent)
            let first = try #require(added.first?.rect.rawValue, "\(name): no added text")
            let last = try #require(added.last?.rect.rawValue)
            #expect(last.minY > first.maxY - 0.5, "\(name): the text takes more than one line")
            let next = try #require(texts.first { NSLocationInRange(source.range(of: "第二段").location, $0.sourceRange) })
            let unitStart = try #require(texts.first { NSLocationInRange(unit.location, $0.sourceRange) })
            let unitTop = placement == .replace ? first.minY : unitStart.rect.minY
            for offset in [unit.location, unit.location + 2, NSMaxRange(unit) - 1] {
                #expect(document.documentPoint(forCharOffset: offset) != nil, "\(name) offset \(offset)")
                let y = documentY(offset)
                if placement == .replace {
                    #expect(abs(y - first.minY) < 1, "\(name) offset \(offset): \(y) vs \(first)")
                } else {
                    #expect(y >= unitTop - 0.5 && y < first.minY, "\(name) offset \(offset): \(y)")
                }
            }
            // A place read from any line of the text scrolls back to the unit, before the text's
            // end: never to the next paragraph.
            for line in added.map(\.rect.rawValue) {
                let back = documentY(sourceOffset(line.midY))
                #expect(back >= unitTop - 0.5 && back <= line.minY + 0.5, "\(name) line \(line): back to \(back)")
                #expect(back < next.rect.rawValue.minY - 0.5)
            }
        }
    }

    @Test("a replaced unit that starts outside the BMP keeps every character, its first too")
    func replacedUnitStartingOutsideTheBMP() async throws {
        let body = "<p>😀第一段。</p><p>第二段。</p>"
        let plain = try await layout(body, supply: { _ in [] })
        let unit = try #require(plain.units.first).sourceRange
        let laid = try await layout(body) { _ in [BrowserTextSupplement(unit: 0, text: "The first.", placement: .replace)] }
        let kept = laid.texts.filter { $0.sourceRange.length > 0 && $0.sourceRange.location < NSMaxRange(unit) }
        let covered = Set(kept.flatMap { $0.sourceRange.location..<NSMaxRange($0.sourceRange) })
        #expect(covered == Set(unit.location..<NSMaxRange(unit)), "\(kept.map(\.sourceRange))")
        #expect(kept.allSatisfy { $0.rect.width < 0.5 })
        #expect(laid.first("第一段") == nil)
        let added = try #require(laid.added.first)
        #expect(abs(added.rect.minX) < 0.5, "\(added.rect)")
    }

    @Test("a replaced list item keeps its inside number")
    func replacedItemKeepsInsideMarker() throws {
        // Admission reports an inside marker, which layout draws (0.45.0).
        func laidOut(_ supply: (([BrowserTextUnit]) -> [BrowserTextSupplement])?) throws -> (numbers: [String?], drawn: String) {
            var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 600, rootFontSize: 17,
                fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
            config.textSupplements = supply
            let doc = HTMLLayoutDocument(
                input: .currentCompatibility(html: "<html><body><ol><li>第一項。</li></ol></body></html>",
                                             cssTexts: ["body { margin: 0; } ol { margin: 0; list-style-position: inside; }"]),
                configuration: config)
            let texts = try doc.prepareContinuous(validateCapabilities: false).makeDocument().displayList.items
                .compactMap { item -> DisplayTextItem? in
                    if case .text(let text) = item { return text }
                    return nil
                }
            return (texts.filter(\.isListCounter).map(\.renderedTextOverride),
                    texts.filter { !$0.isHiddenText }.map { $0.renderedTextOverride ?? $0.text }.joined())
        }
        let plain = try laidOut(nil)
        let replaced = try laidOut { _ in [BrowserTextSupplement(unit: 0, text: "The first.", placement: .replace)] }
        #expect(!plain.numbers.isEmpty)
        #expect(replaced.numbers == plain.numbers)
        #expect(replaced.drawn.contains("The first."))
        #expect(!replaced.drawn.contains("第一項"), "\(replaced.drawn)")
    }

    @Test("VoiceOver reads added text after its unit, and a replaced unit as its text alone",
          arguments: [BrowserTextSupplement.Placement.after, .replace])
    func spokenTextReadsAddedText(placement: BrowserTextSupplement.Placement) async throws {
        let laid = try await layout("<p>第一段。</p><p>第二段。</p>") { _ in
            [BrowserTextSupplement(unit: 0, text: "The first.", placement: placement)]
        }
        let ranges = BrowserPageGeometry.buildPageRanges(laid.pages, sourceText: laid.sourceText)
        let list = DisplayListBuilder.build(for: laid.pages[0], sourceText: laid.sourceText)
        let spoken = list.spokenText(pageText: (laid.sourceText as NSString).substring(with: ranges[0]),
                                     pageRange: ranges[0], paragraphRanges: laid.paragraphRanges)
        let translation = try #require(spoken.range(of: "The first."), "\(spoken)")
        let second = try #require(spoken.range(of: "第二段"), "\(spoken)")
        #expect(translation.upperBound <= second.lowerBound, "\(spoken)")
        if placement == .after {
            let first = try #require(spoken.range(of: "第一段"), "\(spoken)")
            #expect(first.upperBound <= translation.lowerBound, "\(spoken)")
        } else {
            #expect(!spoken.contains("第一段"), "\(spoken)")
        }
    }

    @Test("a replaced unit's characters take no room, with the reader's letter spacing and bold")
    func replacedUnitTakesNoRoomWithSpacing() async throws {
        let body = "<p>第一段的文字，相當長的一段。</p>"
        let laid = try await layout(body, css: "p { letter-spacing: 0.3em; font-weight: bold; }") { _ in
            [BrowserTextSupplement(unit: 0, text: "The first.", placement: .replace)]
        }
        let added = try #require(laid.added.first)
        #expect(abs(added.rect.minX) < 0.5, "\(added.rect)")
    }

    @Test("lines of a pre that takes added text keep their look")
    func preLinesKeepTheirLook() async throws {
        // Only a box that takes text is laid out from runs cut at its line feeds.
        let body = "<pre>第一行\n第二行\n\n第四行</pre>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in [BrowserTextSupplement(unit: 0, text: "Line one.", placement: .after)] }
        let added = try #require(laid.added.first)
        let lines = ["第一行", "第二行", "第四行"]
        var shifts: [CGFloat] = []
        for line in lines {
            let before = try #require(plain.first(line), "\(line)")
            let after = try #require(laid.first(line), "\(line)")
            // Its line feed is a run of its own now, so the line's text stops before it.
            #expect(after.sourceRange.location == before.sourceRange.location
                    && NSMaxRange(after.sourceRange) >= NSMaxRange(before.sourceRange) - 1, "\(line) moved in the source")
            #expect(abs(after.rect.minX - before.rect.minX) < 0.5 && abs(after.rect.width - before.rect.width) < 0.5
                    && abs(after.rect.height - before.rect.height) < 0.5, "\(line): \(before.rect) → \(after.rect)")
            shifts.append(after.rect.minY - before.rect.minY)
        }
        #expect(abs(shifts[0]) < 0.5, "the first line stays: \(shifts)")
        // The added text goes under the first line; the lines under it, the blank one too,
        // move down by the same height.
        #expect(shifts[1] >= added.rect.height - 0.5, "\(shifts)")
        #expect(abs(shifts[1] - shifts[2]) < 0.5, "the blank line kept its height: \(shifts)")
        // Every character of the source is on the page as before, the line feeds too.
        func covered(_ laid: Laid) -> Set<Int> {
            Set(laid.texts.filter { !$0.isAddedContent }.flatMap { $0.sourceRange.location..<NSMaxRange($0.sourceRange) })
        }
        #expect(covered(laid) == covered(plain), "\(laid.texts.map(\.sourceRange)) vs \(plain.texts.map(\.sourceRange))")
    }

    @Test("a floated first letter stays beside its text, and goes with it when replaced")
    func firstLetter() async throws {
        let body = "<p class=\"dc\">Once upon a time there was a reader.</p>"
        let css = ".dc::first-letter { float: left; font-size: 3em; line-height: 1; }"
        let plain = try await layout(body, css: css, supply: { _ in [] })
        let letter = try #require(plain.texts.first { $0.renderedTextOverride == nil && $0.sourceRange.length == 1 })
        let after = try await layout(body, css: css) { _ in [BrowserTextSupplement(unit: 0, text: "從前。", placement: .after)] }
        let kept = try #require(after.texts.first { $0.sourceRange == letter.sourceRange })
        #expect(kept.rect == letter.rect)
        let replaced = try await layout(body, css: css) { _ in [BrowserTextSupplement(unit: 0, text: "從前。", placement: .replace)] }
        #expect(!replaced.texts.contains { $0.sourceRange.length > 0 && $0.rect.width > 0.5 })
        let covered = Set(replaced.texts.filter { $0.sourceRange.length > 0 }
            .flatMap { $0.sourceRange.location..<NSMaxRange($0.sourceRange) })
        #expect(covered == Set(0..<(replaced.sourceText as NSString).length), "\(covered.sorted())")
        #expect(replaced.added.first?.rect.minX ?? 99 < 1)
    }

    @Test("text added after a unit in an inline box is in a box of its own")
    func inlineBoxGoesWithTheText() async throws {
        let body = "<p><span style=\"background-color: rgb(255, 128, 0); color: white; padding: 0 4px\">標題</span></p>"
        let plain = try await layout(body, supply: { _ in [] })
        let laid = try await layout(body) { _ in [BrowserTextSupplement(unit: 0, text: "Title", placement: .after)] }
        let orange = { (fill: FillFragment) in fill.color.cgColor.components?.first.map { $0 > 0.99 } == true }
        #expect(plain.fills.filter(orange).count == 1)
        let fills = laid.fills.filter(orange)
        let added = try #require(laid.added.first)
        #expect(fills.count == 2)
        // Around the text with the padding at both ends, on its line.
        #expect(fills.contains { fill in
            let box = fill.rect.rawValue
            return box.minX <= added.rect.minX - 3.5 && box.maxX >= added.rect.maxX + 3.5
                && box.minY >= added.rect.minY - 0.5 && box.maxY <= added.rect.maxY + 0.5
        }, "\(fills.map(\.rect)) \(added.rect)")
        #expect(added.rect.minX >= 3.5, "the start edge's padding")
    }

    @Test("a dialogue bubble's text is in a bubble of its own, as wide as its text")
    func bubbleTakesItsOwnBubble() async throws {
        let bubble = BrowserHostDecoration("bubble")
        let other = BrowserHostDecoration("translated")
        let laid = try await layout("<p>他說：「好的。」然後走了。</p>", segment: { paragraphs in
            let text = paragraphs[0].text as NSString
            let quote = text.range(of: "「好的。」")
            let start = paragraphs[0].sourceRange.location
            return [BrowserParagraphSegmentation(paragraph: 0, pieces: [
                BrowserParagraphPiece(sourceRange: NSRange(location: start, length: quote.location)),
                BrowserParagraphPiece(sourceRange: NSRange(location: start + quote.location, length: quote.length),
                                      shrinksToFit: true, decoration: bubble),
                BrowserParagraphPiece(sourceRange: NSRange(location: start + NSMaxRange(quote),
                                                           length: text.length - NSMaxRange(quote))),
            ])]
        }) { _ in [BrowserTextSupplement(unit: 1, text: "OK.", placement: .after, decoration: other)] }
        let decorated = laid.fills.filter { $0.hostDecoration == other }
        let fill = try #require(decorated.first)
        let added = try #require(laid.added.first)
        #expect(fill.rect.rawValue.insetBy(dx: -0.5, dy: -0.5).contains(added.rect.rawValue))
        #expect(fill.rect.width < 150, "shrinks to its text: \(fill.rect)")
        let after = try #require(laid.first("然後"))
        #expect(after.rect.minY >= fill.rect.maxY - 0.5)
    }

    @Test("a page of nothing but added text is found by where in the text it starts")
    func pageOfAddedTextIsAPosition() async throws {
        let long = Array(repeating: "A long translation line.", count: 40).joined(separator: " ")
        let laid = try await layout("<p>第一段。</p><p>第二段。</p>", css: "p { line-height: 20px; }", height: 200) { _ in
            [BrowserTextSupplement(unit: 0, text: long, placement: .after),
             BrowserTextSupplement(unit: 1, text: long, placement: .after)]
        }
        let ranges = BrowserPageGeometry.buildPageRanges(laid.pages, sourceText: laid.sourceText)
        let starts = BrowserPageGeometry.buildPageAddedStarts(laid.pages, sourceText: laid.sourceText)
        let inside = starts.indices.filter { starts[$0] != nil }
        #expect(inside.count >= 4, "\(ranges) \(starts)")
        for page in inside {
            let found = BrowserPageGeometry.pageIndex(forCharOffset: ranges[page].location, addedIndex: starts[page],
                                                      ranges: ranges, addedStarts: starts, sourceText: laid.sourceText)
            #expect(found == page, "page \(page): \(ranges) \(starts)")
        }
        // In order through each translation, and the last unit's at the chapter's end.
        let firstAnchor = NSMaxRange(laid.units[0].sourceRange)
        let lastAnchor = NSMaxRange(laid.units[1].sourceRange)
        let firstStarts = inside.filter { ranges[$0].location == firstAnchor }.compactMap { starts[$0] }
        #expect(!firstStarts.isEmpty && firstStarts == firstStarts.sorted() && Set(firstStarts).count == firstStarts.count)
        #expect(inside.contains { ranges[$0].location == lastAnchor }, "\(lastAnchor) \(ranges)")
    }

    @Test("pages of added text beside added text are each a place of their own")
    func sideBySideAddedPagesArePlaces() async throws {
        let long = Array(repeating: "A long translation line.", count: 40).joined(separator: " ")
        let laid = try await layout("<table><tr><td>左格。</td><td>右格。</td></tr></table><p>後。</p>",
                                    css: "td { width: 50%; vertical-align: top; } p, td { line-height: 20px; }",
                                    height: 200) { _ in
            [BrowserTextSupplement(unit: 0, text: long, placement: .after),
             BrowserTextSupplement(unit: 1, text: long, placement: .after)]
        }
        let ranges = BrowserPageGeometry.buildPageRanges(laid.pages, sourceText: laid.sourceText)
        let starts = BrowserPageGeometry.buildPageAddedStarts(laid.pages, sourceText: laid.sourceText)
        let places = ranges.indices.map { "\(ranges[$0].location):\(starts[$0].map(String.init) ?? "-")" }
        #expect(ranges.count >= 4 && starts.compactMap { $0 }.count >= 2, "\(places)")
        #expect(Set(places).count == places.count, "\(places)")
        for page in ranges.indices {
            let found = BrowserPageGeometry.pageIndex(forCharOffset: ranges[page].location, addedIndex: starts[page],
                                                      ranges: ranges, addedStarts: starts, sourceText: laid.sourceText)
            #expect(found == page, "page \(page): \(places)")
        }
    }

    @Test("units come in document order, a float's before the text beside it")
    func unitsInDocumentOrderBesideAFloat() async throws {
        let laid = try await layout("<div><span style=\"float: left\">甲</span>乙</div><p>丙</p>", supply: { _ in [] })
        #expect(laid.units.map(\.text) == ["甲", "乙", "丙"], "\(laid.units.map(\.text))")
    }

    @Test("a page that goes on from added text is a place of its own, in place of the text too")
    func pagesGoingOnFromAddedTextArePlaces() async throws {
        let long = Array(repeating: "A long translation line.", count: 30).joined(separator: " ")
        for placement in [BrowserTextSupplement.Placement.after, .replace] {
            let laid = try await layout("<p>第一段。</p><p>第二段。</p><p>第三段。</p>",
                                        css: "p { line-height: 20px; }", height: 200) { _ in
                [BrowserTextSupplement(unit: 0, text: long, placement: placement),
                 BrowserTextSupplement(unit: 1, text: "Short.", placement: placement)]
            }
            let ranges = BrowserPageGeometry.buildPageRanges(laid.pages, sourceText: laid.sourceText)
            let starts = BrowserPageGeometry.buildPageAddedStarts(laid.pages, sourceText: laid.sourceText)
            // Every page is found again by its own place: a turn never lands where it was.
            let places = ranges.indices.map { "\(ranges[$0].location):\(starts[$0].map(String.init) ?? "-")" }
            #expect(Set(places).count == places.count, "\(placement): \(places)")
            for page in ranges.indices {
                let found = BrowserPageGeometry.pageIndex(forCharOffset: ranges[page].location, addedIndex: starts[page],
                                                          ranges: ranges, addedStarts: starts, sourceText: laid.sourceText)
                #expect(found == page, "\(placement) page \(page): \(places)")
            }
            // A place in a unit is on the page its text starts on.
            let first = laid.units[0].sourceRange
            for offset in [first.location, first.location + 2] {
                let found = BrowserPageGeometry.pageIndex(forCharOffset: offset, addedIndex: nil, ranges: ranges,
                                                          addedStarts: starts, sourceText: laid.sourceText)
                #expect(found == 0, "\(placement) offset \(offset): \(places)")
            }
            let third = laid.units[2].sourceRange.location
            let thirdPage = BrowserPageGeometry.pageIndex(forCharOffset: third, addedIndex: nil, ranges: ranges,
                                                          addedStarts: starts, sourceText: laid.sourceText)
            #expect(laid.pages[thirdPage].fragments.contains { fragment in
                if case .text(let text) = fragment { return NSLocationInRange(third, text.sourceRange) }
                return false
            }, "\(placement): \(places)")
            if placement == .replace {
                #expect(laid.first("第一段") == nil && laid.first("第二段") == nil && laid.first("第三段") != nil)
            }
        }
    }

    @Test("a line feed the text keeps ends a unit, as a break does, and lays out as before")
    func keptLineFeedsEndUnits() async throws {
        let body = "<pre>第一行\n第二行\n\n第四行</pre><p style=\"white-space: pre-line\">甲\n乙</p>"
        let plain = try await layout(body, supply: { _ in [] })
        #expect(plain.units.map(\.text) == ["第一行", "第二行", "第四行", "甲", "乙"], "\(plain.units.map(\.text))")
        let laid = try await layout(body) { units in
            units.indices.map { BrowserTextSupplement(unit: $0, text: "T\($0)", placement: .after) }
        }
        let replaced = try await layout(body) { units in
            units.indices.map { BrowserTextSupplement(unit: $0, text: "R\($0)", placement: .replace) }
        }
        let rows = replaced.added.map(\.rect.minY)
        #expect(rows.count == 5 && zip(rows, rows.dropFirst()).allSatisfy { $0 < $1 }, "one line each: \(rows)")
        #expect(replaced.first("第一行") == nil)
        let lines = ["第一行", "第二行", "第四行"].compactMap { laid.first($0)?.rect }
        let added = laid.added.map(\.rect)
        try #require(lines.count == 3 && added.count == 5)
        #expect(lines[0].maxY <= added[0].minY + 0.5 && added[0].maxY <= lines[1].minY + 0.5
                && lines[1].maxY <= added[1].minY + 0.5 && added[1].maxY <= lines[2].minY + 0.5, "\(lines) \(added)")
    }

    @Test("in vertical text the added text is a column of its own after its unit's")
    func verticalTextTakesItsOwnColumn() async throws {
        let laid = try await layout("<p>第一段。</p><p>第二段。</p>", writingMode: .verticalRTL) { _ in
            [BrowserTextSupplement(unit: 0, text: "第一段的譯文", placement: .after)]
        }
        let first = try #require(laid.first("第一段"))
        let added = try #require(laid.added.first)
        let second = try #require(laid.first("第二段"))
        // Columns run right to left.
        #expect(added.rect.maxX <= first.rect.minX + 0.5 && second.rect.maxX <= added.rect.minX + 0.5,
                "\(first.rect) \(added.rect) \(second.rect)")
    }
}
