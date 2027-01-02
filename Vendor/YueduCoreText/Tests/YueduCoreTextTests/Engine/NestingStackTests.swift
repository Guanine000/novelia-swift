import Foundation
import Testing
import UIKit
@testable import YueduCoreText

/// Layout recurses once per level of nesting. It runs on `LayoutStack`'s 8 MB threads, and
/// the parse bounds markup at `HTMLNestingLimit.maximumDepth` levels, so a level has to stay
/// small enough for that many to fit: these depths on a 512 KB thread, the size of the Swift
/// concurrency threads layout ran on before, keep it so. An unoptimized build copies a whole `ComputedStyle` (a kilobyte) for every
/// `node.style.x` it reads and a whole `InlineRun` (2.4 KB) for every run it touches. Measured
/// on Xcode 27, the innermost block's lines take about 190 KB and each level of nesting 20 KB
/// more (the box-tree builder took 57 KB a level until its style reads moved out of it); the
/// CI toolchain's frames are about half as large again. These depths fit both. The test
/// process dies when one stops fitting: the first thing to check is what grew
/// `ComputedStyle`, `InlineRun`, `BlockLayout.layOut` or `InlineLayout.layoutLines`. A stored
/// field added to `ComputedStyle` can grow every function that copies a run on the CI
/// toolchain alone, though the style's size stays the same (0.35.0's `caption-side`):
/// compare the frames of CI's own object files, not a local build's.
struct NestingStackTests {
    @Test(arguments: [
        ("<div>", "</div>", 4),
        // Two boxes a level, and the line that holds each inline-block is laid out in between.
        ("<span style=\"display:inline-block\"><div>", "</div></span>", 2),
        // A table in a cell, as deep as admission takes them (`TableSupport.maximumTableNesting`):
        // a table and a cell a level, and the table's own layout in between.
        ("<table><tr><td>", "</td></tr></table>", 2),
        // A third table in a cell is laid out as blocks (`TableSupport.flatteningTablesPastLimits`):
        // the table and its cell a level each, as deep as its elements; its rows give way.
        ("<table><tr><td>", "</td></tr></table>", 3),
        // `display: table` boxes in one another, each in the anonymous row and cell CSS puts
        // there: from the third on, the anonymous boxes give way and each is one block.
        ("<div style=\"display:table\">", "</div>", 4),
        // An inline-table with rows in a cell, laid out from its line.
        ("<table><tr><td><span style=\"display:inline-table\"><span style=\"display:table-row\">"
            + "<span style=\"display:table-cell\">", "</span></span></span></td></tr></table>", 1),
    ])
    func nestedBlocksFitASecondaryThreadsStack(open: String, close: String, depth: Int) {
        let html = "<html><body>" + String(repeating: open, count: depth) + "<p>x</p>"
            + String(repeating: close, count: depth) + "</body></html>"
        let done = DispatchSemaphore(value: 0)
        let laidOut = LockedFlag()
        let thread = Thread {
            let config = BrowserLayoutConfig(renderWidth: 350, renderHeight: 800, rootFontSize: 17,
                                             fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
            let document = BrowserLayoutDocument(html: html, cssTexts: [], config: config, imageLoader: { _ in nil })
            if (try? document.makeLayout(containerSize: CGSize(width: 350, height: 800))) != nil { laidOut.set() }
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        #expect(laidOut.value)
    }
}

/// What each level of nesting costs, read off the stack itself: a fresh thread's stack is
/// zero pages, so the lowest byte layout wrote is how deep it went. Measured on Xcode 27, a
/// nested block takes 20 KB a level and a nested flex container, which is laid out by
/// `FlexLayout` between two `BlockLayout` frames, 23 KB. The CI toolchain's frames are about
/// half as large again; the limit leaves room for that and fails before a stack does.
struct NestingStackCostTests {
    private static func stackUsed(open: String, close: String, depth: Int) -> Int {
        stackUsed("<html><body>" + String(repeating: open, count: depth) + "<p>x</p>"
            + String(repeating: close, count: depth) + "</body></html>")
    }

    private static func stackUsed(_ html: String) -> Int {
        let done = DispatchSemaphore(value: 0)
        let used = LockedCount()
        let thread = Thread {
            let me = pthread_self()
            let top = UInt(bitPattern: pthread_get_stackaddr_np(me))
            let config = BrowserLayoutConfig(renderWidth: 350, renderHeight: 800, rootFontSize: 17,
                                             fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
            let document = BrowserLayoutDocument(html: html, cssTexts: [], config: config, imageLoader: { _ in nil })
            _ = try? document.makeLayout(containerSize: CGSize(width: 350, height: 800))
            var address = top - UInt(pthread_get_stacksize_np(me))
            while address < top, UnsafePointer<UInt8>(bitPattern: address)?.pointee == 0 { address += 1 }
            used.set(Int(top - address))
            done.signal()
        }
        thread.stackSize = 8 * 1024 * 1024
        thread.start()
        done.wait()
        return used.value
    }

    @Test(arguments: [
        ("<div>", "</div>"),
        ("<div style=\"display:flex\">", "</div>"),
        ("<div style=\"display:flex;flex-direction:column\"><span>a</span>", "</div>"),
    ])
    func aLevelOfNestingStaysWithinItsShare(open: String, close: String) {
        let perLevel = (Self.stackUsed(open: open, close: close, depth: 8)
            - Self.stackUsed(open: open, close: close, depth: 4)) / 4
        // In the log, so a toolchain's figures can be read off a run.
        print("stack use, \(open): \(Self.stackUsed(open: open, close: close, depth: 1) / 1024) KB at depth 1, \(Self.stackUsed(open: open, close: close, depth: 4) / 1024) KB at depth 4, \(perLevel / 1024) KB a level")
        #expect(perLevel > 0)
        #expect(perLevel < 40 * 1024, "\(open): \(perLevel / 1024) KB a level")
    }

    /// Inline elements in one another, in a paragraph, a ruby's reading and its base: the
    /// box-tree builder collects each by recursing once per element. The CI toolchain gave the
    /// reading's collector a 270 KB frame; two levels ran past a test thread's 512 KB stack and
    /// its guard page, and the test went on to pass while another thread died later. A level
    /// that adds nothing past the deepest point of laying the line out reads as 0 here.
    @Test(arguments: [
        ("<p>", "x", "</p>"),
        ("<p><ruby>漢<rt>", "a", "</rt></ruby></p>"),
        ("<p><ruby>", "漢", "<rt>かん</rt></ruby></p>"),
    ])
    func aLevelOfInlineNestingStaysWithinItsShare(before: String, text: String, after: String) {
        func html(_ depth: Int) -> String {
            "<html><body>" + before + String(repeating: "<span>", count: depth) + text
                + String(repeating: "</span>", count: depth) + after + "</body></html>"
        }
        let perLevel = (Self.stackUsed(html(8)) - Self.stackUsed(html(4))) / 4
        // In the log, so a toolchain's figures can be read off a run.
        print("stack use, <span> in \(before): \(Self.stackUsed(html(1)) / 1024) KB at depth 1, \(Self.stackUsed(html(8)) / 1024) KB at depth 8, \(perLevel / 1024) KB a level")
        #expect(perLevel < 40 * 1024, "<span> in \(before): \(perLevel / 1024) KB a level")
    }
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func set(_ value: Int) { lock.lock(); count = value; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}
