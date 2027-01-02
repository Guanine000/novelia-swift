import Foundation
import SwiftSoup
import Testing
import UIKit
@testable import YueduCoreText

/// A chapter nested thousands of levels deep, the shape markup takes when it never closes an
/// element, laid out through each entry point a host uses, from a Swift concurrency thread
/// (512 KB of stack). The parse bounds the tree (`HTMLNestingLimit`) and the layout runs on a
/// `LayoutStack` thread; an entry that recursed on its caller's stack, or a tree left
/// unbounded, kills the test process. Run in a release build as well: there a level of
/// `<font>` measured 33 KB of stack, half again as much as in a debug build.
struct DeepNestingTests {
    enum Chain: String, CaseIterable, CustomTestStringConvertible {
        /// An unclosed `<div>` per paragraph: blocks in blocks.
        case div
        /// An unclosed `<font>` per paragraph, ended by a `<br>`: inline elements in one
        /// another, every paragraph in one line box's worth of inline nesting.
        case font

        static let depth = 3000

        var html: String {
            let paragraphs = (0..<Self.depth).map { index -> String in
                switch self {
                case .div: "<div>第\(index)段"
                case .font: "<font color=\"#333333\">第\(index)段<br>"
                }
            }
            return "<html><body>" + paragraphs.joined() + "<img src=\"deep.png\"></body></html>"
        }

        var testDescription: String { rawValue }
    }

    private static func config() -> BrowserLayoutConfig {
        BrowserLayoutConfig(renderWidth: 300, renderHeight: 480, rootFontSize: 17,
                            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white)
    }

    private static func evaluation(_ chain: Chain) async throws -> sending BrowserChapterEvaluation {
        let document = try await BrowserChapterDocument.parse(input: .currentCompatibility(html: chain.html, cssTexts: []))
        return await BrowserChapterDocument.evaluate(document, configuration: config())
    }

    /// Every paragraph's text, in order, none missing.
    private static func showsEveryParagraph(_ text: String) -> Bool {
        var searchStart = text.startIndex
        for index in 0..<Chain.depth {
            guard let found = text.range(of: "第\(index)段", range: searchStart..<text.endIndex) else { return false }
            searchStart = found.upperBound
        }
        return true
    }

    private static func callerStack() -> Int { pthread_get_stacksize_np(pthread_self()) }

    @Test(arguments: Chain.allCases)
    func pagedOwnerLaysOutEveryParagraph(_ chain: Chain) async throws {
        let (shown, pages) = try await SmallStackCaller().call { _ in
            let evaluation = try await Self.evaluation(chain)
            let owner = try BrowserPageLayoutOwner(evaluation: evaluation, imageLoader: { _ in nil }, generation: 0)
            let facts = try await owner.prepare()
            return (Self.showsEveryParagraph(facts.sourceText), try await owner.finish().count)
        }
        #expect(shown)
        #expect(pages > 1)
    }

    @Test(arguments: Chain.allCases)
    func viewportOwnerLaysOutTheChapter(_ chain: Chain) async throws {
        let (shown, lines, height) = try await SmallStackCaller().call { _ in
            let evaluation = try await Self.evaluation(chain)
            let owner = try await LayoutStack.run(evaluation) {
                try BrowserViewportLayoutOwner(document: HTMLLayoutDocument(evaluation: $0))
            }
            let snapshot = try await owner.layout(in: CGRect(x: 0, y: 0, width: 300, height: 4000))
            return (Self.showsEveryParagraph(owner.facts.sourceText), snapshot.retainedLineCount,
                    snapshot.document.contentHeight)
        }
        #expect(shown)
        #expect(lines > 0)
        #expect(height > 4000)
    }

    @Test(arguments: Chain.allCases)
    func continuousDocumentLaysOutTheChapter(_ chain: Chain) async throws {
        let shown = try await SmallStackCaller().call { _ in
            let evaluation = try await Self.evaluation(chain)
            let layout = try await LayoutStack.run(evaluation) {
                try HTMLLayoutDocument(evaluation: $0).prepareContinuous(validateCapabilities: false)
            }
            let document = await LayoutStack.perform(layout) { $0.makeDocument(paintsPageBackground: false) }
            return Self.showsEveryParagraph(document.sourceText)
        }
        #expect(shown)
    }

    /// Read by hosts before layout, wherever they happen to be.
    @Test(arguments: Chain.allCases)
    func resourceReferencesFindTheDeepestPicture(_ chain: Chain) async throws {
        let sources = try await SmallStackCaller().call { _ in try HTMLResourceReferences.imageSources(in: chain.html) }
        #expect(sources == ["deep.png"])
    }

    /// Levels below `root`, counted without recursion.
    private static func deepest(below root: Element) -> Int {
        var deepest = 0
        var pending: [(Element, Int)] = [(root, 0)]
        while let (element, depth) = pending.popLast() {
            deepest = max(deepest, depth)
            pending += element.children().array().map { ($0, depth + 1) }
        }
        return deepest
    }

    /// A chain thousands deep comes out of the parse as deep as the limit allows, with its
    /// text: the element at `maximumDepth`, a copy of a descendant under it, and the leaf
    /// content of that copy.
    @Test func theLimitBoundsAChainWithItsText() throws {
        func chain(_ depth: Int) -> String {
            "<html><body>" + String(repeating: "<div>", count: depth) + "x" + String(repeating: "</div>", count: depth)
                + "</body></html>"
        }
        let limit = HTMLNestingLimit.maximumDepth
        #expect(try Self.deepest(below: #require(HTMLNestingLimit.parse(chain(limit)).body())) == limit)
        let rebuilt = try HTMLNestingLimit.parse(chain(Chain.depth))
        #expect(try Self.deepest(below: #require(rebuilt.body())) == limit + 2)
        #expect(try rebuilt.body()?.text() == "x")
    }

    /// A document without a `<body>` (framesets, which nest in one another) is bounded from
    /// its root, and finding that it has none does not walk the tree recursively.
    @Test func aDocumentWithoutABodyIsBoundedFromItsRoot() async throws {
        let html = "<html><head></head>" + String(repeating: "<frameset>", count: Chain.depth * 10) + "</html>"
        let deepest = try await SmallStackCaller().call { _ in try Self.deepest(below: HTMLNestingLimit.parse(html)) }
        #expect(deepest <= HTMLNestingLimit.maximumDepth + 2)
    }

    /// An owner whose initializer throws runs no `deinit` to stop its executor, so an executor
    /// starts its thread only with its first job: given none, nothing keeps it.
    @Test func anExecutorGivenNoWorkStartsNoThread() {
        weak var released: LayoutStackExecutor?
        do {
            let executor = LayoutStackExecutor()
            released = executor
        }
        #expect(released == nil)
    }

    /// Work on a layout thread is the awaiting task's own: it sees the task's cancellation and
    /// its task-local values, which layout reads to stop early (`LayoutAbandonment`).
    @Test func workOnALayoutThreadKeepsItsTask() async throws {
        let seen = try await LayoutAbandonment.$whenCancelled.withValue(true) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await LayoutStack.run(()) { _ in
                    (stack: Self.callerStack(), cancelled: Task.isCancelled, abandons: LayoutAbandonment.whenCancelled)
                }
            }.value
        }
        #expect(seen.stack >= LayoutStack.stackSize)
        #expect(seen.cancelled)
        #expect(seen.abandons)
    }
}

/// Calls from a thread with a Swift concurrency thread's stack, 512 KB, wherever the test
/// itself runs: what an entry point does on its caller's thread happens there.
private actor SmallStackCaller {
    private let executor = LayoutStackExecutor(stackSize: 512 * 1024)

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    deinit { executor.stop() }

    func call<Output: Sendable>(_ body: @Sendable (isolated SmallStackCaller) async throws -> Output) async throws -> Output {
        // 512 KB and the guard page under it.
        #expect(pthread_get_stacksize_np(pthread_self()) < 1 << 20)
        return try await body(self)
    }
}
