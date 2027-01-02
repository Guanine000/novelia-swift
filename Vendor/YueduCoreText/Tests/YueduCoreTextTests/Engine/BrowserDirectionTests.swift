import CoreGraphics
import CoreText
import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import YueduCoreText

/// `direction` and the HTML `dir` attribute: a right-to-left block's lines start at the
/// right and read from there.
@MainActor
struct BrowserDirectionTests {
    static let width: CGFloat = 300

    static func pages(_ body: String, css: String = "", lang: String = "he") async throws -> [PageFragments] {
        var config = BrowserLayoutConfig(renderWidth: width, renderHeight: 600, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 40, height: 20), color: .gray)
        let document = BrowserLayoutDocument(
            html: "<html lang=\"\(lang)\"><body>\(body)</body></html>",
            cssTexts: ["body { margin: 0 } p { margin: 0 }", css], config: config, imageLoader: { _ in image })
        return try await document.renderPages(containerSize: CGSize(width: width, height: 600))
    }

    static func texts(_ pages: [PageFragments]) -> [CGRect] {
        BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue).filter { $0.width > 0.5 }
    }

    @Test("a short line in a dir=rtl block ends at the right edge")
    func shortLineStartsAtRight() async throws {
        let rects = Self.texts(try await Self.pages("<div dir=\"rtl\"><p>שורה קצרה.</p></div>"))
        let line = try #require(rects.first)
        #expect(abs(line.maxX - Self.width) < 0.5)
        #expect(line.minX > 100)
    }

    @Test("a line that starts with Latin letters still starts at the right")
    func latinLeadingLineStartsAtRight() async throws {
        let rects = Self.texts(try await Self.pages("<div dir=\"rtl\"><p>Yuedu הוא קורא.</p></div>"))
        let line = try #require(rects.first)
        #expect(abs(line.maxX - Self.width) < 0.5)
    }

    @Test("runs of a right-to-left line follow one another from the right")
    func runsFollowFromRight() async throws {
        let rects = Self.texts(try await Self.pages("<div dir=\"rtl\"><p>עברית <b>מודגש</b> סוף</p></div>"))
        #expect(rects.count == 3)
        guard rects.count == 3 else { return }
        #expect(abs(rects[0].maxX - Self.width) < 0.5)
        #expect(rects[1].maxX <= rects[0].minX + 0.5)
        #expect(rects[2].maxX <= rects[1].minX + 0.5)
    }

    @Test("text-align start is the right, end and left the left, in a right-to-left block")
    func alignmentKeywords() async throws {
        let start = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"text-align:start\">התחלה</p>"))
        let end = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"text-align:end\">סוף</p>"))
        let left = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"text-align:left\">שמאל</p>"))
        #expect(abs((start.first?.maxX ?? 0) - Self.width) < 0.5)
        #expect(abs(end.first?.minX ?? -1) < 0.5)
        #expect(abs(left.first?.minX ?? -1) < 0.5)
    }

    @Test("a justified right-to-left paragraph's last line sits at the right")
    func justifiedLastLineAtRight() async throws {
        let text = String(repeating: "מילה ארוכה ועוד מילה ", count: 6) + "סוף"
        let rects = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"text-align:justify\">\(text)</p>"))
        let last = try #require(rects.last)
        #expect(abs(last.maxX - Self.width) < 0.5)
        #expect(last.minX > 1)
    }

    @Test("text-indent is taken at the right of a right-to-left block's first line")
    func indentAtRight() async throws {
        let rects = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"text-indent:34px\">פסקה</p>"))
        let line = try #require(rects.first)
        #expect(abs(line.maxX - (Self.width - 34)) < 0.5)
    }

    @Test("direction from CSS, and dir=ltr inside a right-to-left block")
    func cssDirectionAndLtrInside() async throws {
        let css = Self.texts(try await Self.pages("<p style=\"direction:rtl\">כיוון</p>"))
        #expect(abs((css.first?.maxX ?? 0) - Self.width) < 0.5)
        let inner = Self.texts(try await Self.pages("<div dir=\"rtl\"><p dir=\"ltr\">Left to right</p></div>", lang: "en"))
        #expect(abs(inner.first?.minX ?? -1) < 0.5)
    }

    @Test("a picture on a right-to-left line sits at the right")
    func pictureAtRight() async throws {
        let pages = try await Self.pages("<div dir=\"rtl\"><img src=\"a.png\"/></div>")
        let picture = try #require(BrowserLayoutTestSupport.allImageFragments(pages).first)
        #expect(abs(picture.rect.rawValue.maxX - Self.width) < 0.5)
    }

    @Test("each piece of a right-to-left line is drawn in that base direction")
    func drawnPiecesKeepBaseDirection() async throws {
        let pages = try await Self.pages("<div dir=\"rtl\"><p>Yuedu הוא קורא.</p></div>")
        let fragment = try #require(BrowserLayoutTestSupport.allTextFragments(pages).first { $0.rect.rawValue.width > 0.5 })
        let line = try #require(fragment.ctLine)
        let paragraph = (CTLineGetGlyphRuns(line) as! [CTRun]).compactMap {
            (CTRunGetAttributes($0) as! [NSAttributedString.Key: Any])[.paragraphStyle] as? NSParagraphStyle
        }.first
        #expect(paragraph?.baseWritingDirection == .rightToLeft)
    }

    @Test("a tap at the right end of a right-to-left line finds its first character")
    func hitTestingReadsFromRight() throws {
        var config = BrowserLayoutConfig(renderWidth: Self.width, renderHeight: 600, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        config.contentInsets = .zero
        let document = BrowserLayoutDocument(
            html: "<html lang=\"he\"><body><p dir=\"rtl\">אבג דהו</p></body></html>",
            cssTexts: ["body { margin: 0 } p { margin: 0 }"], config: config)
        let result = try document.makeLayout(containerSize: CGSize(width: Self.width, height: 600))
        let scroll = BrowserScrollDocument.make(pipeline: result, contentWidth: Self.width, contentInsets: .zero)
        let source = scroll.sourceText as NSString
        let line = try #require(scroll.displayList.items.compactMap { item -> CGRect? in
            guard case .text(let text) = item, text.rect.width > 0.5 else { return nil }
            return text.rect.rawValue
        }.first)
        let right = try #require(BrowserTextGeometry.range(at: CGPoint(x: line.maxX - 2, y: line.midY),
                                                           in: scroll.displayList, source: source))
        let left = try #require(BrowserTextGeometry.range(at: CGPoint(x: line.minX + 2, y: line.midY),
                                                          in: scroll.displayList, source: source))
        #expect(source.substring(with: right) == "א")
        #expect(source.substring(with: left) == "ו")
        let first = try #require(BrowserTextGeometry.rects(in: scroll.displayList, range: right).first)
        #expect(abs(first.maxX - line.maxX) < 0.5)
    }

    @Test("a right-to-left list indents at the right, its marker past the item's right edge")
    func listAtRight() async throws {
        let pages = try await Self.pages("<ol dir=\"rtl\"><li>פריט</li></ol>")
        let fragments = BrowserLayoutTestSupport.allTextFragments(pages).filter { $0.rect.rawValue.width > 0.5 }
        let item = try #require(fragments.first { $0.sourceRange.length > 0 })
        let marker = try #require(fragments.first { $0.sourceRange.length == 0 })
        #expect(abs(item.rect.rawValue.maxX - (Self.width - 40)) < 0.5)
        #expect(abs(marker.rect.rawValue.minX - (Self.width - 40)) < 0.5)
    }

    @Test("a narrower block sits at the right of a right-to-left block")
    func narrowBlockAtRight() async throws {
        let rects = Self.texts(try await Self.pages("<div dir=\"rtl\"><div style=\"width:100px\">קצר</div></div>"))
        let line = try #require(rects.first)
        #expect(abs(line.maxX - Self.width) < 0.5)
        #expect(line.minX >= Self.width - 100 - 0.5)
    }

    @Test("margin-inline-start is the right margin of a right-to-left block")
    func logicalMarginAtRight() async throws {
        let rects = Self.texts(try await Self.pages("<p dir=\"rtl\" style=\"margin-inline-start:30px\">טקסט</p>"))
        #expect(abs((rects.first?.maxX ?? 0) - (Self.width - 30)) < 0.5)
    }

    @Test("direction from CSS decides the logical sides wherever it is declared")
    func cssDirectionBeforeLogicalSides() async throws {
        let list = try await Self.pages("<ol style=\"direction:rtl\"><li>פריט</li></ol>")
        let fragments = BrowserLayoutTestSupport.allTextFragments(list).filter { $0.rect.rawValue.width > 0.5 }
        let item = try #require(fragments.first { $0.sourceRange.length > 0 })
        let marker = try #require(fragments.first { $0.sourceRange.length == 0 })
        #expect(abs(item.rect.rawValue.maxX - (Self.width - 40)) < 0.5)
        #expect(marker.rect.rawValue.maxX <= Self.width + 0.5)
        let padded = Self.texts(try await Self.pages(
            "<p style=\"padding-inline-start:30px; direction:rtl\">טקסט</p>"))
        #expect(abs((padded.first?.maxX ?? 0) - (Self.width - 30)) < 0.5)
    }

    @Test("text-align: end is inherited as the keyword, each block taking its own end")
    func endAlignmentInherited() async throws {
        let rects = Self.texts(try await Self.pages(
            "<div dir=\"rtl\" style=\"text-align:end\"><p>סוף</p><p dir=\"ltr\">End</p></div>"))
        #expect(rects.count == 2)
        guard rects.count == 2 else { return }
        #expect(abs(rects[0].minX) < 0.5)
        #expect(abs(rects[1].maxX - Self.width) < 0.5)
    }

    @Test("an absolutely positioned box in a right-to-left block keeps its left offset")
    func absoluteBoxKeepsLeft() async throws {
        let rects = Self.texts(try await Self.pages(
            "<div dir=\"rtl\" style=\"position:relative; height:100px\">"
            + "<div style=\"position:absolute; top:0; left:10px; width:100px\">א</div></div>"))
        let line = try #require(rects.first)
        #expect(line.maxX <= 110.5 && line.minX >= 9.5)
    }

    @Test("a right-to-left line too long for its box keeps its right edge and overflows left")
    func overwideLineOverflowsLeft() async throws {
        let rects = Self.texts(try await Self.pages(
            "<p dir=\"rtl\" style=\"white-space:nowrap\">" + String(repeating: "מילה ארוכה ", count: 12) + "</p>"))
        let line = try #require(rects.first)
        #expect(abs(line.maxX - Self.width) < 0.5)
        #expect(line.minX < 0)
    }

    @Test("dir=rtl in a vertical chapter changes nothing")
    func verticalChapterIgnoresDirection() async throws {
        func layout(_ dir: String) async throws -> [CGRect] {
            var config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 600, rootFontSize: 17,
                                             fontFamilies: [], textColor: .black, backgroundColor: .white)
            config.contentInsets = .zero
            config.writingMode = .verticalRTL
            let document = BrowserLayoutDocument(
                html: "<html lang=\"ja\"><body><ol\(dir)><li>一つ目</li></ol><div\(dir)><div style=\"height:100px\">縦書き</div></div><p\(dir) style=\"text-indent:2em\">段落です。</p></body></html>",
                cssTexts: ["body { margin: 0 } p { margin: 0 }"], config: config)
            let pages = try await document.renderPages(containerSize: CGSize(width: 300, height: 600))
            return BrowserLayoutTestSupport.allTextFragments(pages).map(\.rect.rawValue)
        }
        let plain = try await layout("")
        let rtl = try await layout(" dir=\"rtl\"")
        #expect(plain == rtl)
    }

    @Test("an inline box's start padding stands at its right in a right-to-left line")
    func inlineStartPaddingAtRight() async throws {
        let rects = Self.texts(try await Self.pages(
            "<p dir=\"rtl\"><span style=\"padding-inline-start:30px\">אב</span></p>"))
        let text = try #require(rects.first)
        #expect(abs(text.maxX - (Self.width - 30)) < 0.5)
    }

    @Test("a right-to-left inline background covers the padding and leaves the margins bare")
    func inlineBackgroundLeavesMarginsBare() async throws {
        let pages = try await Self.pages("<p dir=\"rtl\">אא<span style=\"background-color:#f00; "
            + "margin:0 10px 0 16px; padding:0 4px 0 6px\">בב</span>גג</p>")
        let words = BrowserLayoutTestSupport.allTextFragments(pages)
            .filter { $0.sourceRange.length > 0 && $0.rect.rawValue.width > 0.5 }
            .map(\.rect.rawValue).sorted { $0.minX < $1.minX }
        #expect(words.count == 3)
        guard words.count == 3 else { return }
        let (cc, bb, aa) = (words[0], words[1], words[2])
        var fills: [CGRect] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: fills.append(fill.rect.rawValue)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        pages.forEach { walk($0.fragments) }
        let fill = try #require(fills.first)
        #expect(abs(aa.minX - fill.maxX - 10) < 0.5)
        #expect(abs(fill.maxX - bb.maxX - 4) < 0.5)
        #expect(abs(bb.minX - fill.minX - 6) < 0.5)
        #expect(abs(fill.minX - cc.maxX - 16) < 0.5)
    }

    @Test("a right-to-left paragraph's trailing space moves none of its text")
    func trailingSpaceKeepsRightEdge() async throws {
        let cases: [(String, String)] = [
            ("<p dir=\"rtl\">אב </p>", "<p dir=\"rtl\">אב</p>"),
            ("<p dir=\"rtl\"><span>אב </span></p>", "<p dir=\"rtl\"><span>אב</span></p>"),
            ("<p dir=\"rtl\">אב <b>גד</b> </p>", "<p dir=\"rtl\">אב <b>גד</b></p>"),
            ("<p dir=\"rtl\" style=\"white-space:nowrap\">אב <b>גד</b> </p>",
             "<p dir=\"rtl\" style=\"white-space:nowrap\">אב <b>גד</b></p>"),
            ("<p dir=\"rtl\" style=\"white-space:pre-line\">אב <b>גד</b> </p>",
             "<p dir=\"rtl\" style=\"white-space:pre-line\">אב <b>גד</b></p>"),
            ("<p dir=\"rtl\">אב <img src=\"x\"/> </p>", "<p dir=\"rtl\">אב <img src=\"x\"/></p>"),
        ]
        for (spaced, bare) in cases {
            let withSpace = BrowserLayoutTestSupport.allTextFragments(try await Self.pages(spaced))
                .filter { $0.sourceRange.length > 0 }.map(\.rect.rawValue)
            let without = BrowserLayoutTestSupport.allTextFragments(try await Self.pages(bare))
                .filter { $0.sourceRange.length > 0 }.map(\.rect.rawValue)
            #expect(withSpace.count == without.count, "\(spaced)")
            for (a, b) in zip(withSpace, without) {
                #expect(abs(a.minX - b.minX) < 0.5 && abs(a.maxX - b.maxX) < 0.5, "\(spaced): \(a) vs \(b)")
            }
        }
        let words = String(repeating: "מילה ", count: 40)
        let wrapped = Self.texts(try await Self.pages("<p dir=\"rtl\">\(words)</p>"))
        let lines = Dictionary(grouping: wrapped, by: { Int($0.minY.rounded()) }).sorted { $0.key < $1.key }
        #expect(lines.count > 2)
        for line in lines { #expect(abs((line.value.map(\.maxX).max() ?? 0) - Self.width) < 0.5) }
    }

    @Test("an inline box's edges take their sides from its paragraph's direction, not its own")
    func inlineEdgesFollowParagraph() async throws {
        let ltrInRtl = Self.texts(try await Self.pages(
            "<p dir=\"rtl\"><span dir=\"ltr\" style=\"padding-left:30px\">ab</span></p>"))
        #expect(abs((ltrInRtl.first?.maxX ?? 0) - Self.width) < 0.5)
        let rtlInLtr = BrowserLayoutTestSupport.allTextFragments(try await Self.pages(
            "<p>ab<span dir=\"rtl\" style=\"padding-left:30px\">אב</span></p>"))
            .filter { $0.sourceRange.length > 0 && $0.rect.rawValue.width > 0.5 }
            .map(\.rect.rawValue).sorted { $0.minX < $1.minX }
        #expect(rtlInLtr.count == 2)
        if rtlInLtr.count == 2 { #expect(abs(rtlInLtr[1].minX - rtlInLtr[0].maxX - 30) < 0.5) }
        let leading = Self.texts(try await Self.pages(
            "<p><span dir=\"rtl\">אב</span> cd</p>"))
        #expect(abs(leading.map(\.minX).min() ?? 1) < 0.5)
    }

    @Test("a left-to-right word beside an inline box's edge in a right-to-left paragraph keeps its width")
    func wordBesideEdgeKeepsWidth() async throws {
        let plain = Self.texts(try await Self.pages("<p dir=\"rtl\">xyab</p>"))
        let wordWidth = try #require(plain.first).width
        for (body, rightEdge) in [("<span style=\"padding-left:30px\">xyab</span>", Self.width),
                                  ("<span style=\"padding:0 30px\">xyab</span>", Self.width - 30)] {
            let rects = Self.texts(try await Self.pages("<p dir=\"rtl\">\(body)</p>"))
            #expect(rects.count == 1, "\(body)")
            #expect(abs((rects.first?.width ?? 0) - wordWidth) < 0.5, "\(body): \(rects)")
            #expect(abs((rects.first?.maxX ?? 0) - rightEdge) < 0.5, "\(body): \(rects)")
        }
        let split = Self.texts(try await Self.pages("<p dir=\"rtl\">xy<span style=\"padding-left:30px\">ab</span></p>"))
        #expect(split.count == 2)
        #expect(abs(split.reduce(0) { $0 + $1.width } - wordWidth) < 0.5, "\(split)")
    }

    @Test("a right-to-left list's number reads from the right: its period faces the text")
    func markerReadsFromRight() async throws {
        let pages = try await Self.pages("<ol dir=\"rtl\"><li>אב</li></ol>")
        let marker = try #require(BrowserLayoutTestSupport.allTextFragments(pages)
            .first { $0.sourceRange.length == 0 && $0.rect.rawValue.width > 0.5 })
        let line = try #require(marker.ctLine)
        var xs: [Int: CGFloat] = [:]
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var indices = [CFIndex](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for index in 0..<count { xs[indices[index]] = positions[index].x }
        }
        let number = try #require(xs[0]), period = try #require(xs[1])
        #expect(period < number)
    }

    @Test("a left-to-right document is laid out as before")
    func leftToRightUnchanged() async throws {
        let rects = Self.texts(try await Self.pages("<p>Short line.</p>", lang: "en"))
        #expect(abs(rects.first?.minX ?? -1) < 0.5)
    }
}
