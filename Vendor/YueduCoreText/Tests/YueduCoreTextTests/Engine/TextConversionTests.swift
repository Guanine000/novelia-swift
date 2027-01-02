import SwiftSoup
import Testing
import UIKit
@testable import YueduCoreText

/// 繁簡轉換 (`BrowserLayoutConfig.textConversion`): the chapter is laid out, searched and
/// read aloud as converted, and every offset into it means what it meant before.
@Suite("Converting a chapter's text")
@MainActor
struct TextConversionTests {
    private struct Laid {
        let pages: [PageFragments]
        let sourceText: String
        let diagnostics: [CSSFrontendDiagnostic]
        let footnotes: [String: String]
    }

    private func configuration(_ conversion: ((String) -> String)?, identifier: String = "test") -> BrowserLayoutConfig {
        var config = BrowserLayoutConfig(
            renderWidth: 300, renderHeight: 400, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
        config.textConversion = conversion.map { BrowserTextConversion(identifier: identifier, convert: $0) }
        return config
    }

    private func layout(_ body: String, conversion: ((String) -> String)?) async throws -> Laid {
        var config = configuration(conversion)
        var diagnostics: [CSSFrontendDiagnostic] = []
        config.onDiagnostic = { diagnostics.append($0) }
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>", cssTexts: []),
            configuration: config, imageLoader: { _ in nil })
        let session = try doc.makePageSession()
        try await session.finish()
        return Laid(pages: session.completedPages, sourceText: session.sourceText, diagnostics: diagnostics,
                    footnotes: try doc.prepareContinuous().footnotes)
    }

    @Test("the text is converted as one string, across inline elements, and keeps its offsets")
    func convertsAcrossInlineElements() async throws {
        // Converts a word only whole, as a converter reading context does (复制 → 複製,
        // where 制 alone stays 制).
        let convert: (String) -> String = { $0.replacingOccurrences(of: "复制", with: "複製") }
        let body = "<p>先<b>复</b>制，再<i>粘贴</i>。</p><p>制度</p>"
        let original = try await layout(body, conversion: nil)
        let converted = try await layout(body, conversion: convert)
        #expect(converted.sourceText == original.sourceText.replacingOccurrences(of: "复制", with: "複製"))
        #expect((converted.sourceText as NSString).length == (original.sourceText as NSString).length)
        let shown = BrowserLayoutTestSupport.visibleText(converted.pages, sourceText: converted.sourceText)
        #expect(shown.contains("複製"))
        #expect(shown.contains("制度"))
        let rendered = BrowserLayoutTestSupport.allTextFragments(converted.pages)
        let originalRendered = BrowserLayoutTestSupport.allTextFragments(original.pages)
        #expect(rendered.map(\.sourceRange) == originalRendered.map(\.sourceRange))
    }

    @Test("the public text runs are what a conversion reads, joined with a line feed")
    func publicRunsAreWhatAConversionReads() async throws {
        let body = "<p>先<b>复</b>制<ruby>漢<rt>かん</rt></ruby>字</p><p>次<br>行</p><div>　</div>"
        var received: [String] = []
        _ = try await layout(body, conversion: { received.append($0); return $0 })
        let document = try SwiftSoup.parse("<html><body>\(body)</body></html>")
        let runs = BrowserTextConversion.textRuns(under: try #require(document.body()))
        let texts = runs.map { $0.map { $0.getWholeText() }.joined() }
        #expect(texts == ["先复制漢字", "かん", "次", "行", "　"])
        #expect(!received.isEmpty && received.allSatisfy { $0 == texts.joined(separator: "\n") })
    }

    @Test("a conversion that changes the text's length leaves the chapter as written")
    func lengthChangeLeavesTheTextAsWritten() async throws {
        let body = "<p>门<b>口</b></p>"
        let laid = try await layout(body, conversion: { $0 + "！" })
        #expect(laid.sourceText == "门口")
        #expect(laid.diagnostics.contains { $0.message.hasPrefix("textConversion returned") })
    }

    @Test("a paragraph or a forced line ends the text a conversion reads as one; an annotation reads alone")
    func conversionReadsEachRunOfTextApart() async throws {
        let convert: (String) -> String = { $0.replacingOccurrences(of: "复制", with: "複製") }
        for body in ["<p>恢复</p><p>制度</p>", "<p>恢复<br/>制度</p>"] {
            let original = try await layout(body, conversion: nil)
            let converted = try await layout(body, conversion: convert)
            #expect(converted.sourceText == original.sourceText, "\(body)")
        }
        let ruby = try await layout("<p><ruby>复<rt>fu</rt></ruby><ruby>制<rt>zhi</rt></ruby></p>", conversion: convert)
        #expect(ruby.sourceText.contains("複製"))
    }

    @Test("footnotes shown in place are converted with the text")
    func footnotesAreConverted() async throws {
        let body = "<p>门<a epub:type='noteref' href='#n1'>1</a></p><aside epub:type='footnote' id='n1'>门口</aside>"
        let laid = try await layout(body, conversion: { $0.replacingOccurrences(of: "门", with: "門") })
        #expect(laid.footnotes["n1"] == "門口")
    }

    @Test("an evaluation is reused only under the conversion it was made with")
    func evaluationKeepsItsConversion() throws {
        let input = CSSFrontendInput.currentCompatibility(html: "<html><body><p>门口</p></body></html>", cssTexts: [])
        let evaluation = try BrowserChapterDocument(input: input).evaluate(
            configuration: configuration({ $0 }, identifier: "Hans-Hant"))
        #expect(evaluation.accepts(configuration({ $0 }, identifier: "Hans-Hant")))
        #expect(!evaluation.accepts(configuration({ $0 }, identifier: "Hant-Hans")))
        #expect(!evaluation.accepts(configuration(nil)))
    }

    @Test("a conversion that moves the text's spaces leaves the chapter as written")
    func movedSpacesLeaveTheTextAsWritten() async throws {
        let laid = try await layout("<p>甲\u{3000}\u{3000}乙</p>", conversion: { $0.replacingOccurrences(of: "\u{3000}", with: " ") })
        #expect(laid.sourceText == "甲\u{3000}\u{3000}乙")
        #expect(laid.diagnostics.contains { $0.message.hasPrefix("textConversion moved") })
    }

    @Test("footnotes stay as written when the conversion changes their length, as the text does")
    func footnotesFollowTheTextsLengthRule() async throws {
        let body = "<p>门<a epub:type='noteref' href='#n1'>1</a></p><aside epub:type='footnote' id='n1'>门口</aside>"
        let laid = try await layout(body, conversion: { "！" + $0 })
        #expect(laid.footnotes["n1"] == "门口")
    }
}
