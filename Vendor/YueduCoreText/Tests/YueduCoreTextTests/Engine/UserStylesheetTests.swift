import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// The host's user stylesheet (`CSSFrontendInput.userStylesheet`, CSS Cascade 4 §6.1): after the
/// UA's declarations, before the presentational hints and every author rule.
@MainActor
struct UserStylesheetTests {
    private static func nodes(_ root: ComputedStyleNode) -> [ComputedStyleNode] {
        [root] + root.children.flatMap { child -> [ComputedStyleNode] in
            if case .element(let node) = child { return nodes(node) }
            return []
        }
    }

    private static func tree(_ body: String, author: String = "", user: String?) throws -> [ComputedStyleNode] {
        let sheets = author.isEmpty ? [] : [
            AuthorStylesheet(source: .inline(nodeOrdinal: 0), text: author, sourceOrder: 0, currentCompatibilityOrder: nil,
                             currentCompatibilityOnly: false, media: nil, isAlternate: false),
        ]
        let input = CSSFrontendInput(html: "<html><head></head><body>\(body)</body></html>", stylesheets: sheets,
                                     diagnostics: [], userStylesheet: user)
        var metrics = LayoutMetrics()
        let result = try CurrentCSSFrontend().buildStyleTree(input: input, config: BrowserLayoutConfig(rootFontSize: 20),
                                                             metrics: &metrics)
        return nodes(result.rootNode)
    }

    @Test("a user rule wins over the UA's declarations")
    func userBeatsUserAgent() throws {
        let p = try #require(try Self.tree("<p>A</p>", user: "p { margin-block-start: 0; margin-block-end: 0 }")
            .first { $0.tag == "p" })
        #expect(p.style.marginTop == .px(0))
        #expect(p.style.marginBottom == .px(0))
        let plain = try #require(try Self.tree("<p>A</p>", user: nil).first { $0.tag == "p" })
        #expect(plain.style.marginTop != .px(0), "the UA's 1em")
    }

    @Test("every author rule wins over a user rule, a * rule and a type selector against a class")
    func authorBeatsUser() throws {
        let user = ".standalone { text-align: center; text-indent: 0 } p { color: blue }"
        let star = try #require(try Self.tree("<p class='standalone'>A</p>", author: "* { text-align: left; color: red }",
                                              user: user).first { $0.tag == "p" })
        #expect(star.style.textAlign == .left)
        #expect(star.style.color == .red)
        let type = try #require(try Self.tree("<p class='standalone'>A</p>", author: "p { text-indent: 2em }",
                                              user: user).first { $0.tag == "p" })
        #expect(type.style.textAlign == .center)
        #expect(type.style.textIndent == .length(.px(40)))
    }

    @Test("a presentational hint wins over a user rule")
    func hintBeatsUser() throws {
        let font = try #require(try Self.tree("<p><font color='red'>A</font></p>", user: "font { color: blue }")
            .first { $0.tag == "font" })
        #expect(font.style.color == .red)
    }

    @Test("a user rule on the root reaches a paragraph by inheritance, and an author rule on the paragraph wins")
    func rootDefaultsInherit() throws {
        let user = "html { text-indent: 2em }"
        let inherited = try #require(try Self.tree("<p>A</p>", user: user).first { $0.tag == "p" })
        #expect(inherited.style.textIndent == .length(.px(40)))
        let authored = try #require(try Self.tree("<p>A</p>", author: "* { text-indent: 0 }", user: user)
            .first { $0.tag == "p" })
        #expect(authored.style.textIndent == .length(.px(0)))
    }

    @Test("a user rule matches by specificity, then order, among the user's own")
    func userSpecificity() throws {
        let p = try #require(try Self.tree("<p class='c'>A</p>", user: ".c { color: red } p { color: blue }")
            .first { $0.tag == "p" })
        #expect(p.style.color == .red)
    }

    @Test("@media, ::first-letter and !important are left out of a user sheet, each reported")
    func userSheetLeavesOut() throws {
        let user = """
            p { color: blue; text-indent: 3em !important }
            @media (min-width: 1px) { p { color: red } }
            p::first-letter { font-size: 3em }
            """
        var reports: [String] = []
        _ = CurrentCSSFrontendSupport.userRules(in: user, orderOffset: 0) { reports.append($0.message) }
        #expect(reports.contains { $0.contains("!important") })
        #expect(reports.contains { $0.contains("@media") })
        #expect(reports.contains { $0.contains("::first-letter") })
        let p = try #require(try Self.tree("<p>A</p>", user: user).first { $0.tag == "p" })
        #expect(p.style.color == .blue)
        #expect(p.style.textIndent == .length(.px(0)), "the UA's, not the user's !important")
    }

    @Test("a user sheet leaves the author rules' order and admission as they were")
    func authorRulesUnchanged() throws {
        let author = "p { color: red } .c { color: blue }"
        let html = "<html><head></head><body><p class='c'>A</p></body></html>"
        func input(_ user: String?) -> CSSFrontendInput {
            CSSFrontendInput(html: html, stylesheets: [
                AuthorStylesheet(source: .inline(nodeOrdinal: 0), text: author, sourceOrder: 0,
                                 currentCompatibilityOrder: nil, currentCompatibilityOnly: false, media: nil,
                                 isAlternate: false),
            ], diagnostics: [], userStylesheet: user)
        }
        var metrics = LayoutMetrics()
        let without = try CurrentCSSFrontend.parse(input: input(nil), metrics: &metrics)
        let with = try CurrentCSSFrontend.parse(input: input("p { display: flex } div { color: green }"), metrics: &metrics)
        #expect(with.rules.regular.map(\.order) == without.rules.regular.map(\.order))
        #expect(with.rules.regular.map(\.sourceSelector) == without.rules.regular.map(\.sourceSelector))
        #expect(with.userRules.count == 2)
        #expect(Set(with.userRules.map(\.order)).isDisjoint(with: Set(without.rules.regular.map(\.order))))
    }

    @Test("a block image with auto side margins from the user sheet stands centred on its line")
    func standaloneImageCentres() async throws {
        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 100, height: 60), color: .gray)
        let config = BrowserLayoutConfig(renderWidth: 300, renderHeight: 400, rootFontSize: 17,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        func layout(user: String?, author: String = "") async throws -> CGRect {
            let input = CSSFrontendInput(
                html: "<html><head></head><body><p>A</p><img class='standalone' src='p.png'/><p>B</p></body></html>",
                stylesheets: [
                    AuthorStylesheet(source: .inline(nodeOrdinal: 0), text: "body { margin: 0 } " + author,
                                     sourceOrder: 0, currentCompatibilityOrder: nil, currentCompatibilityOnly: false,
                                     media: nil, isAlternate: false),
                ], diagnostics: [], userStylesheet: user)
            let session = try HTMLLayoutDocument(input: input, configuration: config, imageLoader: { _ in picture })
                .makePageSession()
            try await session.finish()
            return try #require(BrowserLayoutTestSupport.allImageFragments(session.completedPages).first).rect.rawValue
        }
        let user = "img.standalone { display: block; margin-left: auto; margin-right: auto }"
        let centred = try await layout(user: user)
        #expect(abs(centred.midX - 150) < 0.5, "\(centred)")
        let left = try await layout(user: nil)
        #expect(left.minX < 0.5, "\(left)")
        let authored = try await layout(user: user, author: "img { margin-left: 0 }")
        #expect(authored.minX < 0.5, "\(authored)")
    }
}
