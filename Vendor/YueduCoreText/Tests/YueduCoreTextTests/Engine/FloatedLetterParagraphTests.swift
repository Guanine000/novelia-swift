import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// A drop cap's box is a float of its own, but what a reader selects, and what is read aloud,
/// is the paragraph it opens (`BrowserLayoutSemanticContent.paragraphRanges`).
@Suite("Floated first letter and its paragraph")
@MainActor
struct FloatedLetterParagraphTests {
    nonisolated static let float = "style='float:left;font-size:3em'"

    private static let badge = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 10, height: 10), color: .gray)

    private func paragraphs(_ body: String, css: [String] = [], loads: Bool = false) throws -> [String] {
        let config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: 400, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let document = BrowserLayoutDocument(html: "<html><body>\(body)</body></html>", cssTexts: css,
                                             config: config, imageLoader: { _ in loads ? Self.badge : nil })
        let result = try document.makeLayout(containerSize: CGSize(width: 300, height: 400))
        let source = result.sourceText as NSString
        return BrowserLayoutSemanticContent.paragraphRanges(in: result.rootBox).map { source.substring(with: $0) }
    }

    @Test("a floated letter belongs to the paragraph it opens", arguments: [
        "<p>前段。</p><p><span \(float)>從</span>前有一座山。</p>",
        "<p>前段。</p><p><b \(float)><i>從</i></b>前有一座山。</p>",
        "<p>前段。</p><div><span \(float)>從</span>前有一座山。</div>",
    ])
    func floatedLetter(body: String) throws {
        #expect(try paragraphs(body) == ["前段。", "從前有一座山。"])
    }

    @Test("a floated ::first-letter belongs to its paragraph, with its punctuation")
    func firstLetterPseudoElement() throws {
        #expect(try paragraphs("<p>「從前有一座山。」</p><p>後段。</p>",
                               css: ["p::first-letter { float: left; font-size: 3em }"])
            == ["「從前有一座山。」", "後段。"])
    }

    @Test("a one-letter word keeps the text after its space")
    func oneLetterWord() throws {
        #expect(try paragraphs("<p><span \(Self.float)>A</span> long time ago.</p>") == ["A long time ago."])
    }

    @Test("beside a block, the letter goes with the text it opens and not with the block")
    func textBeforeABlock() throws {
        #expect(try paragraphs("<div><span \(Self.float)>從</span>前有一座山。<p>山上有座廟。</p></div>")
            == ["從前有一座山。", "山上有座廟。"])
    }

    @Test("any other float is a paragraph of its own", arguments: [
        ("<p><span \(float)>旁註</span>前有一座山。</p>", ["旁註", "前有一座山。"]),
        ("<p><span \(float)>¥5</span>前有一座山。</p>", ["¥5", "前有一座山。"]),
        ("<p><span \(float)>甲</span><span \(float)>從</span>前有一座山。</p>", ["甲", "從前有一座山。"]),
        ("<p>前文<span \(float)>[1]</span>後文</p>", ["前文", "[1]", "後文"]),
        ("<div><div \(float)><p>從</p></div>前有一座山。</div>", ["從", "前有一座山。"]),
        ("<span \(float)>從</span><p>前有一座山。</p>", ["從", "前有一座山。"]),
        ("<h1>從</h1><p>前有一座山。</p>", ["從", "前有一座山。"]),
    ])
    func otherFloats(body: String, expected: [String]) throws {
        #expect(try paragraphs(body) == expected)
    }

    @Test("a badge the host adds to the letter changes no paragraph", arguments: [true, false])
    func addedContent(loads: Bool) throws {
        let badge = "<img data-added-content src='badge'>"
        #expect(try paragraphs("<p><span \(Self.float)>A\(badge)</span>bc</p>", loads: loads) == ["Abc"])
    }
}
