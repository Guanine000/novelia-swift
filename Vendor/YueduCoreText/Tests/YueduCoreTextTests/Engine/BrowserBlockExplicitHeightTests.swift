import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// Explicit block heights resolve for every absolute unit, not just px
/// literals; percentages keep the indefinite-containing-block auto behavior.
struct BrowserBlockExplicitHeightTests {

    private func makeLayout(
        _ html: String, width: CGFloat = 390, height: CGFloat = 800
    ) throws -> BrowserLayoutDocument.BrowserLayoutPipelineResult {
        let config = BrowserLayoutConfig(
            renderWidth: width, renderHeight: height, rootFontSize: 16,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let doc = BrowserLayoutDocument(html: html, cssTexts: [], config: config, imageLoader: nil)
        return try doc.makeLayout(containerSize: CGSize(width: width, height: height))
    }

    @Test func emHeightIsHonored() throws {
        let layout = try makeLayout("""
            <html><body style="margin: 0;">
            <div style="height: 4.2em; font-size: 16px;"><p style="margin: 0; line-height: 20px;">一行</p></div>
            </body></html>
            """)
        let box = layout.rootBox.children[0]
        #expect(abs(box.frame.height - 4.2 * 16) < 0.5)
    }

    @Test func remAndPtHeightsAreHonored() throws {
        let layout = try makeLayout("""
            <html><body style="margin: 0;">
            <div style="height: 2rem;"><p style="margin: 0;">a</p></div>
            <div style="height: 30pt;"><p style="margin: 0;">b</p></div>
            </body></html>
            """)
        #expect(abs(layout.rootBox.children[0].frame.height - 32) < 0.5)
        #expect(abs(layout.rootBox.children[1].frame.height - 40) < 0.5)
    }

    @Test func vhHeightResolvesAgainstViewport() throws {
        let layout = try makeLayout("""
            <html><body style="margin: 0;">
            <div style="height: 50vh;"><p style="margin: 0;">a</p></div>
            </body></html>
            """, height: 800)
        #expect(abs(layout.rootBox.children[0].frame.height - 400) < 0.5)
    }

    /// The scroll reader lays a chapter out through a viewport session: its viewport
    /// units resolve against the scroll column, the same lengths a page gives them.
    @Test func viewportSessionResolvesViewportUnits() throws {
        let config = BrowserLayoutConfig(
            renderWidth: 390, renderHeight: 800, rootFontSize: 16,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let html = """
            <html><body style="margin: 0;">
            <div style="height: 50vh;"><p style="margin: 0;">a</p></div>
            <div style="height: 10vw;"><p style="margin: 0;">b</p></div>
            <p style="margin: 0;">end</p>
            </body></html>
            """
        let session = try HTMLLayoutDocument(html: html, configuration: config).makeViewportSession()
        let document = try session.layout(in: CGRect(x: 0, y: 0, width: 390, height: 100_000))
        func top(_ text: String) -> CGFloat? {
            let source = document.sourceText as NSString
            for item in document.displayList.items {
                guard case .text(let found) = item, found.sourceRange.length > 0,
                      NSMaxRange(found.sourceRange) <= source.length,
                      source.substring(with: found.sourceRange) == text else { continue }
                return found.rect.rawValue.minY
            }
            return nil
        }
        let a = try #require(top("a")), b = try #require(top("b")), end = try #require(top("end"))
        #expect(abs(b - a - 400) < 0.5)
        #expect(abs(end - b - 39) < 0.5, "a=\(a) b=\(b) end=\(end)")
    }

    /// A minimum height in viewport units raises a height in them, on a page and in
    /// the scroll reader's viewport session alike.
    @Test func viewportMinimumHeightRaisesViewportHeight() throws {
        let html = """
            <html><body style="margin: 0;">
            <div style="height: 50vh; min-height: 100vh;"><p style="margin: 0;">a</p></div>
            <p style="margin: 0;">end</p>
            </body></html>
            """
        let paged = try makeLayout(html, height: 800)
        #expect(abs(paged.rootBox.children[0].frame.height - 800) < 0.5)
        let config = BrowserLayoutConfig(
            renderWidth: 390, renderHeight: 800, rootFontSize: 16,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let document = try HTMLLayoutDocument(html: html, configuration: config).makeViewportSession()
            .layout(in: CGRect(x: 0, y: 0, width: 390, height: 100_000))
        let source = document.sourceText as NSString
        let tops: [String: CGFloat] = Dictionary(document.displayList.items.compactMap { item in
            guard case .text(let found) = item, found.sourceRange.length > 0,
                  NSMaxRange(found.sourceRange) <= source.length else { return nil }
            return (source.substring(with: found.sourceRange), found.rect.rawValue.minY)
        }, uniquingKeysWith: { first, _ in first })
        let a = try #require(tops["a"]), end = try #require(tops["end"])
        #expect(abs(end - a - 800) < 0.5)
    }

    /// The `<html>` element's viewport units resolve in the scroll reader's viewport
    /// session as in the paged layout: `padding-left: 10vh` of an 800 tall viewport.
    @Test func rootElementViewportUnitsInTheViewportSession() throws {
        let html = "<html style=\"padding-left: 10vh\"><body style=\"margin: 0;\"><p style=\"margin: 0;\">a</p></body></html>"
        let config = BrowserLayoutConfig(
            renderWidth: 390, renderHeight: 800, rootFontSize: 16,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let document = try HTMLLayoutDocument(html: html, configuration: config).makeViewportSession()
            .layout(in: CGRect(x: 0, y: 0, width: 390, height: 100_000))
        let left = document.displayList.items.compactMap { item -> CGFloat? in
            guard case .text(let found) = item, found.sourceRange.length > 0 else { return nil }
            return found.rect.rawValue.minX
        }.min()
        #expect(abs((left ?? 0) - 80) < 0.5, "\(String(describing: left))")
    }

    /// A vertical chapter lays out transposed, its viewport units turned with the axes
    /// (`LogicalFlow.style`): a physical `min-width: 50vw` is half the page's width.
    @Test func verticalMinimumHeightTurnsViewportUnits() throws {
        let physical: ComputedStyle = { var style = ComputedStyle(); style.minWidth = .vw(0.5); return style }()
        let box = BlockBox(style: LogicalFlow.style(physical, mode: .verticalRTL))
        // The canonical viewport: the page's height across, its width down.
        #expect(BlockLayout.usedMinimumHeight(of: box, rootFontSize: 16, writingMode: .horizontal,
                                              textWritingMode: .verticalRTL,
                                              viewportHeight: 390, viewportWidth: 800) == 195)
        let horizontal = BlockBox(style: { var style = ComputedStyle(); style.minHeight = .vw(0.5); return style }())
        #expect(BlockLayout.usedMinimumHeight(of: horizontal, rootFontSize: 16, writingMode: .horizontal,
                                              textWritingMode: .horizontal,
                                              viewportHeight: 800, viewportWidth: 390) == 195)
    }

    @Test func percentHeightStaysAuto() throws {
        let layout = try makeLayout("""
            <html><body style="margin: 0;">
            <div style="height: 50%;"><p style="margin: 0; line-height: 20px;">一行</p></div>
            </body></html>
            """)
        // No definite containing-block height: the box sizes to its content.
        #expect(abs(layout.rootBox.children[0].frame.height - 20) < 0.5)
    }
}
