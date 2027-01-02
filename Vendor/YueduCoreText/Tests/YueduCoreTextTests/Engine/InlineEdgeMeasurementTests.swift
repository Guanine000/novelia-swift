import Testing
import UIKit
@testable import YueduCoreText

/// An inline box's padding and border edges: a shrink-to-fit box measures them as the room
/// they take on the line (it measured their placeholder characters as text, so a float
/// holding a padded label came out narrower or wider than its line), and an edge inside a
/// word opens no line break (U+FFFC is a break opportunity).
@Suite("Inline box edges")
@MainActor
struct InlineEdgeMeasurementTests {
    private func floatWidth(_ span: String) async throws -> CGFloat {
        let result = try await BrowserLayoutTestSupport.layout(
            "<div style='float: left; background-color: #00f'>\(span)</div><p>after</p>",
            cssTexts: ["body, p { margin: 0; font-size: 20px; line-height: 30px; }"])
        var widths: [CGFloat] = []
        func walk(_ fragments: [Fragment]) {
            for fragment in fragments {
                switch fragment {
                case .fill(let fill) where !fill.isBackgroundPaint: widths.append(fill.rect.rawValue.width)
                case .group(let children): walk(children)
                default: break
                }
            }
        }
        result.pages.forEach { walk($0.fragments) }
        return try #require(widths.max())
    }

    @Test("a float is as wide as its line with the padding and border")
    func shrinkToFitCountsPaddingAndBorder() async throws {
        let plain = try await floatWidth("<span>abc</span>")
        let padded = try await floatWidth("<span style='padding: 0 12px'>abc</span>")
        let bordered = try await floatWidth("<span style='border-left: 5px solid red; padding-right: 3px'>abc</span>")
        #expect(abs(padded - plain - 24) < 0.5)
        #expect(abs(bordered - plain - 8) < 0.5)
    }

    @Test("a padded box inside a word moves to the next line with the word, and one after a space does not")
    func edgeInsideAWordOpensNoBreak() async throws {
        let css = ["body, p { margin: 0; font-size: 20px; line-height: 30px; }"]
        let wide = try await BrowserLayoutTestSupport.layout("<p>xx foo</p>", cssTexts: css)
        // Room for "xx foo" and not for the "bar" that follows it.
        let width = try #require(BrowserLayoutTestSupport.fragment("foo", in: wide)).rect.rawValue.maxX + 5
        let word = try await BrowserLayoutTestSupport.layout(
            "<p style='width: \(width)px'>xx foo<span style='padding-left: 4px'>bar</span></p>", cssTexts: css)
        let foo = try #require(BrowserLayoutTestSupport.fragment("foo", in: word)).rect.rawValue
        let bar = try #require(BrowserLayoutTestSupport.fragment("bar", in: word)).rect.rawValue
        let xx = try #require(BrowserLayoutTestSupport.fragment("xx", in: word)).rect.rawValue
        #expect(foo.minY > xx.minY + 1)
        #expect(abs(foo.minY - bar.minY) < 0.01)
        let spaced = try await BrowserLayoutTestSupport.layout(
            "<p style='width: \(width)px'>xx foo <span style='padding-left: 4px'>bar</span></p>", cssTexts: css)
        let foo2 = try #require(BrowserLayoutTestSupport.fragment("foo", in: spaced)).rect.rawValue
        let bar2 = try #require(BrowserLayoutTestSupport.fragment("bar", in: spaced)).rect.rawValue
        let xx2 = try #require(BrowserLayoutTestSupport.fragment("xx", in: spaced)).rect.rawValue
        #expect(abs(foo2.minY - xx2.minY) < 0.01)
        #expect(bar2.minY > foo2.minY + 1)
    }
}
