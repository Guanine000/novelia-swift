import Testing
import UIKit
@testable import YueduCoreText

/// The reader's paragraph spacing is a gap between paragraphs, like the margin it joins, and
/// an unforced page break discards the rest of it as it does a margin (CSS Fragmentation
/// §5.2). Kept, it started the next page that far down, and a box whose background covers
/// its spacing reached onto the next page with nothing else.
@Suite("Paragraph spacing at a page break")
@MainActor
struct ParagraphSpacingBreakTests {
    private func layout(_ body: String, paragraphSpacing: CGFloat) async throws -> [PageFragments] {
        let config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: 200, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white,
            paragraphSpacing: paragraphSpacing)
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body { margin: 0; } p { margin: 0; line-height: 20px; }"]),
            configuration: config)
        let session = try doc.makePageSession()
        try await session.finish()
        return session.completedPages
    }

    private func texts(on page: PageFragments) -> [TextFragment] {
        var result: [TextFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .text(let text): result.append(text)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return result
    }

    private func boxes(on page: PageFragments) -> [FillFragment] {
        var result: [FillFragment] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: result.append(fill)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        walk(page.fragments)
        return result
    }

    /// Eight one-line paragraphs 45pt apart: the fifth ends at the page's bottom, its
    /// spacing past it.
    private static func paragraphs(style: String = "") -> String {
        (0..<8).map { "<p style=\"\(style)\">段\($0)</p>" }.joined()
    }

    @Test("the page after a break in a paragraph's spacing starts at its top")
    func nextPageStartsAtTop() async throws {
        let pages = try await layout(Self.paragraphs(), paragraphSpacing: 25)
        #expect(pages.count == 2)
        let first = try #require(texts(on: pages[1]).first)
        #expect(abs(first.rect.minY) < 0.5)
    }

    @Test("a paragraph's background ends with the page its text ends on")
    func backgroundEndsWithItsPage() async throws {
        let pages = try await layout(Self.paragraphs(style: "background: #eee"), paragraphSpacing: 25)
        #expect(pages.count == 2)
        let last = try #require(boxes(on: pages[0]).last)
        #expect(abs(last.rect.maxY - 200) < 0.5)
        // Every background on the next page is a paragraph of its own, the first at the top.
        #expect(boxes(on: pages[1]).count == texts(on: pages[1]).count)
        let top = try #require(boxes(on: pages[1]).first)
        #expect(abs(top.rect.minY) < 0.5)
        #expect(abs(top.rect.height - 45) < 0.5)
    }

    @Test("a box moved with its first line leaves no page holding only backgrounds")
    func noPageOfBackgroundsAlone() async throws {
        let box = "padding-top: 170px; background: #eee"
        let pages = try await layout("<p>前文</p><p style=\"\(box)\">甲</p><p style=\"\(box)\">乙</p>",
                                     paragraphSpacing: 30)
        #expect(pages.count == 3)
        for page in pages {
            #expect(!texts(on: page).isEmpty)
        }
    }

    @Test("a row that moves to the next page keeps its items' text on that page")
    func flexRowStaysOnPage() async throws {
        let pages = try await layout(
            "<p style=\"line-height: 160px\">前</p><div style=\"display: flex; align-items: flex-end\">"
                + "<div>一</div><div>二<br>三<br>四</div></div><p>後</p>",
            paragraphSpacing: 25)
        for page in pages {
            for text in texts(on: page) {
                #expect(text.rect.minY > -0.5 && text.rect.maxY < 200.5, "\(text.rect)")
            }
        }
    }

    @Test("backgrounds beside a float that runs onto the next page stay their own height")
    func besideFloatKeepsBackgrounds() async throws {
        let float = "<div style=\"float: left; width: 100px\">"
            + (0..<10).map { "<p style=\"background: #eee\">左\($0)</p>" }.joined() + "</div>"
        let pages = try await layout(float + String(repeating: "<p>右邊的文字。</p>", count: 12), paragraphSpacing: 25)
        #expect(pages.count > 1)
        for page in pages {
            for box in boxes(on: page) {
                #expect(box.rect.height < 45.5, "\(box.rect)")
            }
        }
    }

    @Test("a height a box was stretched to is not paragraph spacing")
    func minHeightIsKept() async throws {
        let pages = try await layout(
            "<p style=\"min-height: 210px; background: #eee\">甲</p><p>乙</p>", paragraphSpacing: 25)
        #expect(pages.count == 2)
        let tail = try #require(boxes(on: pages[1]).first)
        #expect(abs(tail.rect.minY) < 0.5 && abs(tail.rect.height - 10) < 0.5, "\(tail.rect)")
        let next = try #require(texts(on: pages[1]).first)
        #expect(abs(next.rect.minY - 10) < 0.5, "\(next.rect)")
    }

    @Test("a box around columns ends where its columns do")
    func sideBySideKeepsItsGap() async throws {
        let column = "<div style=\"background: #ddd; line-height: 20px\">" + (0..<10).map { "一\($0)" }.joined(separator: "<br>") + "</div>"
        let pages = try await layout(
            "<div style=\"display: flex; background: #eee\">\(column)\(column)</div>", paragraphSpacing: 25)
        #expect(pages.count == 2)
        for box in boxes(on: pages[1]) {
            #expect(box.rect.height < 25.5, "\(box.rect)")
        }
    }

    @Test("a positioned box keeps its place after spacing above it")
    func positionedBoxKeepsPlace() async throws {
        let pages = try await layout(
            "<div style=\"position: relative; height: 300px\"><p>甲</p>"
                + "<div style=\"position: absolute; top: 240px; left: 0; line-height: 20px\">標</div></div>",
            paragraphSpacing: 25)
        #expect(pages.count == 2)
        let label = try #require(texts(on: pages[1]).first)
        #expect(abs(label.rect.minY - 40) < 0.5, "\(label.rect)")
    }

    @Test("spacing crossing a break is discarded with a positioned box after it")
    func positionedBoxKeepsTheSpacingDiscardable() async throws {
        let pages = try await layout(
            "<div style=\"position: relative\"><p style=\"padding-top: 180px\">甲</p>"
                + "<div style=\"position: absolute; top: 0; left: 0; line-height: 20px\">標</div><p>乙</p></div>",
            paragraphSpacing: 25)
        #expect(pages.count == 2)
        #expect(texts(on: pages[0]).contains { abs($0.rect.minY) < 0.5 })
        let next = try #require(texts(on: pages[1]).first)
        #expect(abs(next.rect.minY) < 0.5, "\(next.rect)")
    }

    @Test("a box held taller than its content keeps that height when its last child's spacing crosses a break")
    func minHeightAncestorKeepsItsHeight() async throws {
        let lines = (0..<10).map { "行\($0)" }.joined(separator: "<br>")
        let pages = try await layout(
            "<div style=\"min-height: 250px; background: #eee\"><p>\(lines)</p></div><p>後</p>",
            paragraphSpacing: 25)
        #expect(pages.count == 2)
        let tail = try #require(boxes(on: pages[1]).first)
        #expect(abs(tail.rect.minY) < 0.5 && abs(tail.rect.height - 50) < 0.5, "\(tail.rect)")
        let next = try #require(texts(on: pages[1]).first)
        #expect(abs(next.rect.minY - 50) < 0.5, "\(next.rect)")
    }

    @Test("a paragraph ending beside a float's end is not drawn over by the next")
    func besideFloatEndKeepsOneAnswer() async throws {
        let lines = (0..<20).map { "行\($0)" }.joined(separator: "<br>")
        let pages = try await layout(
            "<div style=\"float: left; width: 100px; height: 410px\"></div>"
                + "<p style=\"background: #eee\">\(lines)</p><p>後</p>",
            paragraphSpacing: 25)
        for page in pages {
            for text in texts(on: page) where text.sourceRange.length > 0 {
                let covered = boxes(on: page).filter { $0.rect.minY < text.rect.minY + 0.5 && $0.rect.maxY > text.rect.maxY - 0.5 }
                let ownLine = covered.isEmpty || (text.rect.minX >= 100 - 0.5)
                #expect(ownLine, "\(text.rect) under \(covered.map(\.rect))")
            }
        }
        let after = pages.flatMap { texts(on: $0) }.last
        let page = try #require(pages.first { texts(on: $0).contains { $0.rect == after?.rect } })
        for box in boxes(on: page) {
            #expect(box.rect.maxY <= (after?.rect.minY ?? 0) + 0.5, "後 at \(after?.rect as Any) is under \(box.rect)")
        }
    }

    @Test("without paragraph spacing a page after a break starts where it did")
    func noSpacingNoChange() async throws {
        let pages = try await layout(Self.paragraphs(), paragraphSpacing: 0)
        #expect(pages.count == 1)
        #expect(texts(on: pages[0]).count == 8)
    }
}
