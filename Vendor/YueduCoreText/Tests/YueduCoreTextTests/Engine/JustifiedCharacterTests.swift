import CoreText
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// Justifying a line spreads its characters with kerns and changes none of them: a kern on
/// part of a character of several UTF-16 units splits it, and 𠮷 (U+20BB7) drew as two
/// missing glyphs.
@MainActor
struct JustifiedCharacterTests {
    struct Line {
        let glyphs: [CGGlyph]
        let fonts: Set<String>
        let width: CGFloat
    }

    /// Each line of `body` as Core Text shaped it, in order.
    private static func lines(_ body: String, align: String, css: String = "", vertical: Bool) async throws -> [Line] {
        let layout = try await BrowserLayoutTestSupport.webKitReference(
            "<p>\(body)</p>", css: "p{text-align:\(align);margin:0;\(css)}", vertical: vertical)
        var seen: [CTLine] = []
        for fragment in BrowserLayoutTestSupport.allTextFragments(layout.pages) {
            if let line = fragment.ctLine, !seen.contains(where: { $0 === line }) { seen.append(line) }
        }
        return seen.map { line in
            var glyphs: [CGGlyph] = []
            var fonts: Set<String> = []
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                var own = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &own)
                glyphs += own
                let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                fonts.insert(CTFontCopyPostScriptName(font) as String)
            }
            return Line(glyphs: glyphs, fonts: fonts,
                        width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)
                            - CTLineGetTrailingWhitespaceWidth(line)))
        }
    }

    /// A character of each kind that has several UTF-16 units: a surrogate pair, an emoji and
    /// an emoji of several, a Han character with a variation selector, kana and a letter with
    /// a combining mark, half-width kana with its voicing mark.
    nonisolated static let characters = [
        "𠮷", "\u{1F600}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{845B}\u{E0100}",
        "か\u{309A}", "e\u{301}", "\u{FF76}\u{FF9E}",
    ]

    @Test("A justified line draws the glyphs an unjustified one does, and fills its measure",
          arguments: characters, [false, true])
    func glyphsSurviveJustification(character: String, vertical: Bool) async throws {
        let body = String(repeating: "永\(character)字", count: 60)
        try await Self.expectJustified(body, vertical: vertical)
    }

    /// The last character of a line gives its letter spacing up before the gaps grow. Split,
    /// it was measured as two missing glyphs, and a line with no room for them stayed ragged.
    @Test("A line that ends with such a character gives up its whole letter spacing",
          arguments: ["𠮷", "\u{845B}\u{E0100}"], [false, true])
    func lastCharacterGivesUpItsLetterSpacing(character: String, vertical: Bool) async throws {
        try await Self.expectJustified(String(repeating: character, count: 120), css: "letter-spacing:1.3px;",
                                       vertical: vertical)
    }

    private static func expectJustified(_ body: String, css: String = "", vertical: Bool) async throws {
        let plain = try await lines(body, align: "left", css: css, vertical: vertical)
        let justified = try await lines(body, align: "justify", css: css, vertical: vertical)
        try #require(plain.count > 2 && plain.count == justified.count)
        for (index, (before, after)) in zip(plain, justified).enumerated() {
            #expect(before.glyphs == after.glyphs, "line \(index)")
            #expect(before.fonts == after.fonts, "line \(index)")
        }
        let measure: CGFloat = vertical ? 760 : 350
        for (index, line) in justified.dropLast().enumerated() {
            #expect(abs(line.width - measure) < 0.1, "line \(index) is \(line.width) long")
        }
    }
}
