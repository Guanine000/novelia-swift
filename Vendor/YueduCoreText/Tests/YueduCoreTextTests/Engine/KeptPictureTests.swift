import Testing
import UIKit
@testable import YueduCoreText
import YueduCoreTextTypography

/// A picture a client adds after a paragraph's last character (`BrowserAddedContent`), the
/// Reader app's comment badge, never starts a line alone. A horizontal line with no room for it
/// gives up blank space around its punctuation to keep it; failing that, and in vertical text,
/// the character before it goes down with it, and the line it leaves is not spread out.
@Suite("Added pictures keep their character's line")
@MainActor
struct KeptPictureTests {
    private static let em: CGFloat = 20
    private static let mark = BrowserAddedContent.attributeName
    private static let ideographs = Array("天地玄黃宇宙洪荒日月盈昃辰宿列張寒來暑往秋收冬藏閏餘成歲律呂調陽雲騰致雨露結為霜")
    /// Text with a comma and a full stop in every eight characters: blank to give up.
    private static let punctuated = Array("天地玄，黃宇宙。洪荒日，月盈昃。辰宿列，張寒來。暑往秋，收冬藏。閏餘成，歲律呂。")

    private struct Laid {
        let pages: [PageFragments]
        let source: String
        let elapsed: Duration
        var texts: [TextFragment] { BrowserLayoutTestSupport.allTextFragments(pages) }
        var badges: [ImageFragment] { BrowserLayoutTestSupport.allImageFragments(pages).filter(\.isAddedContent) }
    }

    private func layout(_ body: String, vertical: Bool = false, style: CJKTypographyStyle = .simplified,
                        css: String = "") async throws -> Laid {
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 16), color: .gray)
        var config = BrowserLayoutConfig(
            renderWidth: vertical ? 400 : 200, renderHeight: vertical ? 200 : 800, rootFontSize: Self.em,
            fontFamilies: [style == .traditional ? "PingFangTC-Regular" : "PingFangSC-Regular"],
            textColor: .black, backgroundColor: .white)
        config.cjkTypographyStyle = style
        config.writingMode = vertical ? .verticalRTL : .horizontal
        let doc = HTMLLayoutDocument(
            input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                         cssTexts: ["body,p{margin:0} p{line-height:1.5}" + css]),
            configuration: config, imageLoader: { _ in image })
        let clock = ContinuousClock()
        let start = clock.now
        let session = try doc.makePageSession()
        try await session.finish()
        return Laid(pages: session.completedPages, source: session.sourceText, elapsed: clock.now - start)
    }

    private func badge(width: CGFloat = 0.6, link: String = "") -> String {
        "<a href=\"comments://p\" style=\"\(link)\"><img src=\"badge\" \(Self.mark) style=\"width:\(width)em;height:0.8em\"/></a>"
    }

    /// Where along the block a rect sits: its line in horizontal text, its column in vertical.
    private func line(_ rect: CGRect, vertical: Bool) -> Int {
        Int(((vertical ? -rect.midX : rect.midY) / (Self.em * 1.5)).rounded(.down))
    }

    /// How far into its line a rect starts.
    private func inset(_ rect: CGRect, vertical: Bool) -> CGFloat { vertical ? rect.minY : rect.minX }

    /// How many characters the first line holds, after `prefix`.
    private func capacity(prefix: String = "", vertical: Bool = false, style: CJKTypographyStyle = .simplified,
                          css: String = "") async throws -> Int {
        let laid = try await layout(prefix + "<p>\(String(Self.ideographs))</p>", vertical: vertical, style: style, css: css)
        let first = try #require(laid.texts.first)
        return laid.texts.filter { line($0.rect.rawValue, vertical: vertical) == line(first.rect.rawValue, vertical: vertical) }
            .reduce(0) { $0 + $1.sourceRange.length }
    }

    private func text(_ characters: [Character], count: Int) -> String {
        String((0..<count).map { characters[$0 % characters.count] })
    }

    @Test("with no punctuation to give, the character before the badge goes down with it",
          arguments: [false, true])
    func characterGoesDown(besideAFloat: Bool) async throws {
        let prefix = besideAFloat ? "<div style=\"float:left;width:2em;height:6em\"></div>" : ""
        let count = try await capacity(prefix: prefix)
        let laid = try await layout(prefix + "<p>\(text(Self.ideographs, count: count))\(badge())</p>")
        let badge = try #require(laid.badges.first).rect.rawValue
        let last = try #require(laid.texts.first { NSLocationInRange(count - 1, $0.sourceRange) }).rect.rawValue
        #expect(line(badge, vertical: false) == line(last, vertical: false), "the badge's line holds the last character")
        #expect(last.minX < badge.minX, "after it, not alone at the line's start")
        let first = try #require(laid.texts.first)
        #expect(first.sourceRange.length == count - 1, "the first line keeps the rest: \(first.sourceRange)")
    }

    @Test("a line gives up its punctuation's blank to keep the badge, its text and offsets untouched",
          arguments: [false, true])
    func punctuationGivesWay(besideAFloat: Bool) async throws {
        let prefix = besideAFloat ? "<div style=\"float:left;width:2em;height:6em\"></div>" : ""
        let count = try await capacity(prefix: prefix)
        let body = text(Self.punctuated, count: count)
        let plain = try await layout(prefix + "<p>\(body)</p>")
        let laid = try await layout(prefix + "<p>\(body)\(badge())</p>")
        let badge = try #require(laid.badges.first).rect.rawValue
        let lines = Set(laid.texts.map { line($0.rect.rawValue, vertical: false) })
        #expect(lines.count == 1, "one line: \(laid.texts.map(\.rect))")
        #expect(lines.first == line(badge, vertical: false), "the badge on it")
        #expect(laid.texts.map(\.sourceRange) == plain.texts.map(\.sourceRange))
        let end = try #require(laid.texts.last).rect.rawValue.maxX
        let right = try #require(plain.texts.last).rect.rawValue.maxX
        #expect(end <= badge.minX + 0.5, "the text ends before the badge: \(end) \(badge)")
        #expect(badge.maxX <= right + 0.5, "and the badge where the plain line ends: \(badge) \(right)")
    }

    @Test("Traditional Chinese, its punctuation centred, gives way too")
    func traditionalGivesWay() async throws {
        let count = try await capacity(style: .traditional)
        let body = text(Self.punctuated, count: count)
        let laid = try await layout("<p>\(body)\(badge(width: 0.4))</p>", style: .traditional)
        let badge = try #require(laid.badges.first).rect.rawValue
        #expect(Set(laid.texts.map { line($0.rect.rawValue, vertical: false) }) == [line(badge, vertical: false)])
    }

    @Test("an atomic unit before the badge goes down with it whole")
    func atomicUnitGoesDown() async throws {
        let count = try await capacity()
        let laid = try await layout("<p>\(text(Self.ideographs, count: count - 1))<ruby>漢<rt>han</rt></ruby>\(badge())</p>")
        let badge = try #require(laid.badges.first).rect.rawValue
        let first = try #require(laid.texts.first).rect.rawValue
        #expect(line(badge, vertical: false) > line(first, vertical: false))
        #expect(badge.minX > Self.em / 2, "the ruby before it on its line: \(badge)")
    }

    @Test("vertical text keeps the badge by taking the character down, never by squeezing")
    func verticalTakesTheCharacterDown() async throws {
        let count = try await capacity(vertical: true)
        let laid = try await layout("<p>\(text(Self.punctuated, count: count))\(badge())</p>", vertical: true)
        let badge = try #require(laid.badges.first).rect.rawValue
        let last = try #require(laid.texts.first { NSLocationInRange(count - 1, $0.sourceRange) }).rect.rawValue
        let first = try #require(laid.texts.first).rect.rawValue
        #expect(line(badge, vertical: true) == line(last, vertical: true))
        #expect(line(badge, vertical: true) > line(first, vertical: true), "a column of its own")
        #expect(inset(last, vertical: true) < inset(badge, vertical: true))
    }

    @Test("followed by more text, the badge takes its character down rather than squeezing")
    func midTextTakesTheCharacterDown() async throws {
        let count = try await capacity()
        let laid = try await layout("<p>\(text(Self.punctuated, count: count))\(badge())後文。</p>")
        let badge = try #require(laid.badges.first).rect.rawValue
        let last = try #require(laid.texts.first { NSLocationInRange(count - 1, $0.sourceRange) }).rect.rawValue
        #expect(line(badge, vertical: false) == line(last, vertical: false))
        #expect(line(badge, vertical: false) > line(try #require(laid.texts.first).rect.rawValue, vertical: false))
    }

    @Test("a justified line the badge's character left is set as a last line, not spread")
    func shortLineIsNotSpread() async throws {
        let count = try await capacity(css: "p{text-align:justify}")
        let laid = try await layout("<p>\(text(Self.ideographs, count: count))\(badge())</p>", css: "p{text-align:justify}")
        let first = try #require(laid.texts.first)
        #expect(first.sourceRange.length == count - 1)
        #expect(first.rect.rawValue.width < CGFloat(count) * Self.em - Self.em / 2,
                "\(count - 1) characters at their own width: \(first.rect)")
    }

    @Test("a forced break before the badge's text still ends its line, though the paragraph would fit on one")
    func forcedBreakStays() async throws {
        let laid = try await layout("<p>天地<br/>玄\(badge())</p>")
        let badge = try #require(laid.badges.first).rect.rawValue
        let first = try #require(laid.texts.first).rect.rawValue
        let last = try #require(laid.texts.last).rect.rawValue
        #expect(line(last, vertical: false) == line(first, vertical: false) + 1, "two lines: \(laid.texts.map(\.rect))")
        #expect(line(badge, vertical: false) == line(last, vertical: false))
    }

    @Test("a line may end between one badge's character and the next's")
    func adjacentBadgesBreakBetween() async throws {
        let laid = try await layout("<p>" + (0..<12).map { "\(Self.ideographs[$0])\(badge())" }.joined() + "</p>")
        let right = CGFloat(200) + 0.5
        #expect(laid.badges.count == 12)
        #expect(laid.badges.allSatisfy { $0.rect.rawValue.maxX <= right }, "\(laid.badges.map(\.rect))")
        #expect(laid.texts.allSatisfy { $0.rect.rawValue.maxX <= right })
        #expect(laid.badges.allSatisfy { $0.rect.rawValue.minX > Self.em / 2 }, "none alone at a line's start")
    }

    /// The text before a word gives a line its last break opportunity, which the line takes
    /// rather than one inside the word.
    @Test("a word goes down whole with its badge, never split")
    func wordGoesDownWhole() async throws {
        var pushed = 0
        for length in 1...24 {
            let body = String(repeating: "x", count: length) + " a quick brown fox jumps over the lazy dog Wonderful"
            let laid = try await layout("<p>\(body)\(badge())</p>")
            let source = laid.source as NSString
            var starts: [Int: Int] = [:]
            for text in laid.texts {
                let row = line(text.rect.rawValue, vertical: false)
                starts[row] = min(starts[row] ?? .max, text.sourceRange.location)
            }
            for start in starts.values where start > 0 {
                #expect(source.character(at: start - 1) == 0x20, "\(length): a line starts inside a word at \(start)")
            }
            let badge = try #require(laid.badges.first).rect.rawValue
            #expect(badge.minX > Self.em / 2, "\(length): the badge after its word")
            if starts[line(badge, vertical: false)] == source.range(of: "Wonderful").location { pushed += 1 }
        }
        #expect(pushed > 0, "some width takes the word down")
    }

    @Test("a word that fills its line keeps it, and the badge starts the next")
    func longWordKeepsItsLine() async throws {
        let word = "Incomprehensibilities"
        let plain = try await layout("<p>\(word)</p>")
        let width = try #require(plain.texts.first).rect.rawValue.width
        let css = "p{width:\(Int(width.rounded(.up)) + 2)px}"
        let laid = try await layout("<p>\(word)\(badge())</p>", css: css)
        let badge = try #require(laid.badges.first).rect.rawValue
        let first = try #require(laid.texts.first)
        #expect(laid.texts.count == 1 && first.sourceRange.length == (word as NSString).length, "\(laid.texts.map(\.sourceRange))")
        #expect(line(badge, vertical: false) == line(first.rect.rawValue, vertical: false) + 1)
    }

    @Test("a word too long for any line breaks as it would without the badge")
    func tooLongWordBreaksAsWithout() async throws {
        let word = "re&shy;pre&shy;sen&shy;ta&shy;tion&shy;al&shy;ly"
        let css = "p{width:5em;hyphens:manual}"
        let plain = try await layout("<p>\(word)</p>", css: css)
        let laid = try await layout("<p>\(word)\(badge())</p>", css: css)
        #expect(laid.texts.map(\.sourceRange) == plain.texts.map(\.sourceRange), "\(laid.texts.map(\.sourceRange))")
        #expect(laid.texts.allSatisfy { $0.rect.rawValue.maxX <= Self.em * 5 + 0.5 })
    }

    @Test("a badge that starts the next line takes the inline box it opens in along")
    func badgeTakesItsLinkAlong() async throws {
        let word = "Incomprehensibilities"
        let plain = try await layout("<p>\(word)</p>")
        let width = try #require(plain.texts.first).rect.rawValue.width
        let css = "p{width:\(Int(width.rounded(.up)) + 2)px}"
        let laid = try await layout("<p>\(word)\(badge(link: "padding-left:0.5em"))</p>", css: css)
        let badge = try #require(laid.badges.first).rect.rawValue
        let first = try #require(laid.texts.first)
        #expect(line(badge, vertical: false) == line(first.rect.rawValue, vertical: false) + 1)
        #expect(badge.minX >= Self.em / 2 - 0.5, "the link's padding before it: \(badge)")
    }

    @Test("two badges after one character are kept together with it")
    func twoBadgesStayTogether() async throws {
        let count = try await capacity()
        let laid = try await layout("<p>\(text(Self.ideographs, count: count))\(badge(width: 0.3))\(badge(width: 0.3))</p>")
        #expect(laid.badges.count == 2)
        #expect(laid.badges.allSatisfy { $0.rect.rawValue.minX > Self.em / 2 }, "\(laid.badges.map(\.rect))")
        let last = try #require(laid.texts.first { NSLocationInRange(count - 1, $0.sourceRange) }).rect.rawValue
        #expect(laid.badges.allSatisfy { line($0.rect.rawValue, vertical: false) == line(last, vertical: false) })
    }

    @Test("a squeezed line ending in a space and a forced break is aligned as any other")
    func squeezedLineAlignsRight() async throws {
        let css = "p{text-align:right}"
        let count = try await capacity(css: css)
        let laid = try await layout("<p>\(text(Self.punctuated, count: count))\(badge()) <br/>次</p>", css: css)
        let badge = try #require(laid.badges.first).rect.rawValue
        let first = try #require(laid.texts.first).rect.rawValue
        #expect(line(badge, vertical: false) == line(first, vertical: false), "squeezed onto the first line")
        #expect(badge.maxX <= 200.5, "inside the line: \(badge)")
    }

    @Test("a short line the badge left follows text-align-last")
    func shortLineFollowsTextAlignLast() async throws {
        let css = "p{text-align:justify;text-align-last:right}"
        let count = try await capacity(css: css)
        let laid = try await layout("<p>\(text(Self.ideographs, count: count))\(badge())</p>", css: css)
        let first = try #require(laid.texts.first)
        #expect(first.sourceRange.length == count - 1)
        #expect(first.rect.rawValue.minX > Self.em / 2, "set to the right: \(first.rect)")
        #expect(first.rect.rawValue.width < CGFloat(count) * Self.em - Self.em / 2, "not spread: \(first.rect)")
    }

    /// Each line ends in a badge that only fits by squeezing: the work stays with the line,
    /// never with the paragraph. Shaping the paragraph again for each badge would make each
    /// badge cost as much as the whole paragraph. Measured against as many badges that fit
    /// without help, so that only the squeeze is timed, not the pictures.
    @Test("squeezing a paragraph's many badge lines costs little more than badges that fit")
    func manyBadgeLinesCostLittle() async throws {
        let count = try await capacity()
        let squeezed = "<p>" + String(repeating: text(Self.punctuated, count: count) + badge() + "<br/>", count: 300) + "</p>"
        let fitting = "<p>" + String(repeating: text(Self.punctuated, count: count - 3) + badge() + "<br/>", count: 300) + "</p>"
        _ = try await layout(squeezed)
        var fittingTime = Duration.seconds(1_000), squeezedTime = Duration.seconds(1_000)
        var laid: Laid?
        for _ in 0..<2 {
            fittingTime = min(fittingTime, try await layout(fitting).elapsed)
            let run = try await layout(squeezed)
            squeezedTime = min(squeezedTime, run.elapsed)
            laid = run
        }
        let badges = try #require(laid).badges
        #expect(badges.count == 300 && badges.allSatisfy { $0.rect.rawValue.minX > Self.em * CGFloat(count - 2) },
                "every badge kept up at its line's end")
        let ratio = squeezedTime / fittingTime
        #expect(ratio < 2, "squeezed \(squeezedTime), fitting \(fittingTime): \(ratio)×")
    }
}
