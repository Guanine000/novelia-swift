import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// `text-indent: calc(<em> + <px>)`: what a host writes for an indent of N characters when it
/// spaces every character by a letter spacing of its own, since each character then advances
/// its font size plus that spacing and N em alone falls short of N characters.
@MainActor
struct TextIndentCalcTests {
    @Test("a calc() of lengths parses, and a calc() the engine cannot sum stays reported")
    func parses() {
        var sum = CSSCalc()
        sum.em = 2
        sum.px = 6
        #expect(CSSTextIndent.parse("calc(2em + 6px)") == .length(.calc(sum)))
        #expect(CSSTextIndent.declaration("calc(2em + 6px)") == .length(.calc(sum)))
        #expect(CSSTextIndent.declaration("calc(2em * 3)") == .unsupported)
        #expect(CSSTextIndent.declaration("calc(2em + 6px) hanging") == .unsupported)
    }

    private static func nodes(_ root: ComputedStyleNode) -> [ComputedStyleNode] {
        [root] + root.children.flatMap { child -> [ComputedStyleNode] in
            if case .element(let node) = child { return nodes(node) }
            return []
        }
    }

    private static func paragraph(_ body: String, author: String = "", user: String? = nil) throws -> ComputedStyleNode {
        let sheets = author.isEmpty ? [] : [
            AuthorStylesheet(source: .inline(nodeOrdinal: 0), text: author, sourceOrder: 0, currentCompatibilityOrder: nil,
                             currentCompatibilityOnly: false, media: nil, isAlternate: false),
        ]
        let input = CSSFrontendInput(html: "<html><head></head><body>\(body)</body></html>", stylesheets: sheets,
                                     diagnostics: [], userStylesheet: user)
        var metrics = LayoutMetrics()
        let result = try CurrentCSSFrontend().buildStyleTree(input: input, config: BrowserLayoutConfig(rootFontSize: 20),
                                                             metrics: &metrics)
        return try #require(nodes(result.rootNode).first { $0.tag == "p" })
    }

    @Test("the em term resolves against the declaring element's font size, and inherits as a length")
    func resolvesAtTheDeclaringElement() throws {
        let own = try Self.paragraph("<p>A</p>", author: "p { font-size: 30px; text-indent: calc(2em + 6px) }")
        #expect(own.style.textIndent == .length(.px(66)))
        let inherited = try Self.paragraph("<p>A</p>", author: "p { font-size: 30px }",
                                           user: "html { text-indent: calc(2em + 6px) }")
        #expect(inherited.style.textIndent == .length(.px(46)))
        var percent = CSSCalc()
        percent.px = 46
        percent.percent = 0.1
        let keepsPercent = try Self.paragraph("<p>A</p>", author: "p { text-indent: calc(2em + 10% + 6px) }")
        #expect(keepsPercent.style.textIndent == .length(.calc(percent)), "the percentage waits for layout")
    }

    /// Every character's rect, grouped into lines along the flow.
    private static func lines(css: String, writingMode: ReaderWritingMode, letterSpacing: CGFloat,
                              letterSpacesTextIndent: Bool = false) async throws -> [[CGRect]] {
        let text = String(repeating: "永", count: 40)
        var config = BrowserLayoutConfig(renderWidth: 220, renderHeight: 220, rootFontSize: 20,
                                         fontFamilies: ["PingFangSC-Regular"], letterSpacing: letterSpacing,
                                         writingMode: writingMode)
        config.letterSpacesTextIndent = letterSpacesTextIndent
        let doc = HTMLLayoutDocument(html: "<p>\(text)</p>", css: [css], configuration: config)
        let session = try doc.makePageSession()
        try await session.finish()
        let page = try #require(session.completedPages.first)
        let list = DisplayListBuilder.build(for: page, sourceText: session.sourceText)
        let ns = session.sourceText as NSString
        let start = ns.range(of: "永").location
        var lines: [[CGRect]] = []
        var lastKey: CGFloat?
        for offset in start..<(start + 40) {
            guard let rect = list.selectionRects(for: NSRange(location: offset, length: 1)).first else { break }
            let key = writingMode == .horizontal ? rect.minY : rect.minX
            if let lastKey, abs(key - lastKey) < 0.5 { lines[lines.count - 1].append(rect) } else { lines.append([rect]) }
            lastKey = key
        }
        return lines
    }

    @Test("an indent of two characters with the letter spacing summed in sits on the next line's third character",
          arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func indentMeetsTheGrid(writingMode: ReaderWritingMode) async throws {
        let spacing: CGFloat = 3
        let css = "body { margin: 0 } p { margin: 0; text-align: left; text-indent: calc(2em + \(2 * spacing)px) }"
        let lines = try await Self.lines(css: css, writingMode: writingMode, letterSpacing: spacing)
        try #require(lines.count >= 2 && lines[0].count >= 2 && lines[1].count >= 4)
        // A character's selection rect takes half the spacing on either side and stops at the
        // line's start, so the first line's second character is held against the next line's
        // fourth: both sit inside their lines.
        let along: (CGRect) -> CGFloat = { writingMode == .horizontal ? $0.minX : $0.minY }
        #expect(abs(along(lines[0][1]) - along(lines[1][3])) < 0.01,
                "\(lines[0].prefix(3).map(along)) against \(lines[1].prefix(4).map(along))")
        // 2em alone, what every host wrote before, falls short by the spacing of two characters.
        let plain = try await Self.lines(css: css.replacingOccurrences(of: "calc(2em + \(2 * spacing)px)", with: "2em"),
                                         writingMode: writingMode, letterSpacing: spacing)
        try #require(plain.count >= 2 && plain[0].count >= 2 && plain[1].count >= 4)
        #expect(abs(along(plain[1][3]) - along(plain[0][1]) - 2 * spacing) < 0.01)
    }

    // MARK: - letterSpacesTextIndent

    private static func spacedIndent(_ author: String, body: String = "<p>A</p>", spacing: CGFloat = 3,
                                     on: Bool = true) throws -> CSSTextIndent {
        var config = BrowserLayoutConfig(rootFontSize: 20, letterSpacing: spacing)
        config.letterSpacesTextIndent = on
        let input = CSSFrontendInput.currentCompatibility(html: "<html><head></head><body>\(body)</body></html>",
                                                          cssTexts: [author])
        var metrics = LayoutMetrics()
        let result = try CurrentCSSFrontend().buildStyleTree(input: input, config: config, metrics: &metrics)
        return try #require(nodes(result.rootNode).first { $0.tag == "p" }).style.textIndent
    }

    @Test("asked to, an indent of characters takes the host's letter spacing of each")
    func countsTheSpacingOfItsCharacters() throws {
        #expect(try Self.spacedIndent("p { text-indent: 2em }") == .length(.px(46)))
        #expect(try Self.spacedIndent("p { text-indent: 2em; font-size: 30px }") == .length(.px(66)))
        #expect(try Self.spacedIndent("p { text-indent: 2rem }") == .length(.px(46)))
        #expect(try Self.spacedIndent("p { text-indent: calc(2em + 5px) }") == .length(.px(51)))
        #expect(try Self.spacedIndent("p { text-indent: 2em }", spacing: -1) == .length(.px(38)))
        // Counted once, where it is declared, however deep it inherits.
        #expect(try Self.spacedIndent("body { text-indent: 2em }", body: "<div><p>A</p></div>") == .length(.px(46)))
        #expect(try Self.spacedIndent("", body: "<p style='text-indent: 2em'>A</p>") == .length(.px(46)))
    }

    @Test("what is not an indent of characters in the host's spacing is laid out as written")
    func leavesOtherIndents() throws {
        #expect(try Self.spacedIndent("p { text-indent: 2em }", on: false) == .length(.px(40)))
        #expect(try Self.spacedIndent("p { text-indent: 2em }", spacing: 0) == .length(.px(40)))
        #expect(try Self.spacedIndent("p { text-indent: 40px }") == .length(.px(40)))
        #expect(try Self.spacedIndent("p { text-indent: 10% }") == .length(.percent(0.1)))
        #expect(try Self.spacedIndent("p { text-indent: 0 }") == .length(.px(0)))
        #expect(try Self.spacedIndent("p { text-indent: -2em; padding-left: 2em }") == .length(.px(-40)),
                "a hanging indent would leave its box")
        #expect(try Self.spacedIndent("p { text-indent: 2em; letter-spacing: 1px }") == .length(.px(40)))
    }

    @Test("a book's 2em sits on the next line's third character",
          arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func bookIndentMeetsTheGrid(writingMode: ReaderWritingMode) async throws {
        let lines = try await Self.lines(css: "body { margin: 0 } p { margin: 0; text-align: left; text-indent: 2em }",
                                         writingMode: writingMode, letterSpacing: 3, letterSpacesTextIndent: true)
        try #require(lines.count >= 2 && lines[0].count >= 2 && lines[1].count >= 4)
        let along: (CGRect) -> CGFloat = { writingMode == .horizontal ? $0.minX : $0.minY }
        #expect(abs(along(lines[0][1]) - along(lines[1][3])) < 0.01)
    }

    @Test("a chapter evaluated one way is cascaded again for the other")
    func isACascadeInput() {
        let off = BrowserLayoutConfig(letterSpacing: 3)
        var on = off
        on.letterSpacesTextIndent = true
        #expect(off.cascadeInputs != on.cascadeInputs)
    }
}
