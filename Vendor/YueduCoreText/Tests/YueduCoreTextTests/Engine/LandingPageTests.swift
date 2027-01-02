import Testing
import UIKit
@testable import YueduCoreText

/// A step lands on the page the walk is on or a later one, never one already
/// finished, however the arithmetic that moved it rounds.
@Suite("The page a step lands on")
@MainActor
struct LandingPageTests {
    @Test("a float moved to the next page keeps its picture and the text beside it on that page")
    func floatMovedToNextPageKeepsItsPicture() async throws {
        // A float that does not fit under the text above it starts the next page.
        // Its picture then sat at that page's top less a rounding error, was counted
        // on the page before, found no room there and shrank to a point, and the text
        // beside it rose above the page by the picture's height. Which heights round
        // that way depends on the arithmetic, so many are tried.
        let image = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 20, height: 24), color: .gray)
        var failures: [String] = []
        for step in 0..<240 {
            let above = 81 + CGFloat(step) * 0.49
            var config = BrowserLayoutConfig(
                renderWidth: 300, renderHeight: 200, rootFontSize: 17,
                fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
            config.lineHeight = 1.65
            config.paragraphSpacing = 13.6
            let body = """
                <p style='height: \(above)px'>甲</p>\
                <div style='float: right; width: 100px'><img style='width: 100px; height: 120px' src='a.png'/></div>\
                <p>乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙乙</p>
                """
            let doc = HTMLLayoutDocument(
                input: .currentCompatibility(html: "<html><body>\(body)</body></html>",
                                             cssTexts: ["body { margin: 0; } p { margin: 0; }"]),
                configuration: config, imageLoader: { _ in image })
            let session = try doc.makePageSession()
            try await session.finish()
            let pages = session.completedPages
            let pictures = BrowserLayoutTestSupport.allImageFragments(pages)
            let texts = BrowserLayoutTestSupport.allTextFragments(pages)
            if pictures.count != 1 || abs((pictures.first?.rect.height ?? 0) - 120) > 0.5 {
                failures.append("\(above)px: picture \(pictures.map(\.rect))")
            }
            if let high = texts.first(where: { $0.rect.minY < -0.5 }) {
                failures.append("\(above)px: text at \(high.rect.minY)")
            }
        }
        #expect(failures.isEmpty, "\(failures.count) heights: \(failures.prefix(4))")
    }
}
