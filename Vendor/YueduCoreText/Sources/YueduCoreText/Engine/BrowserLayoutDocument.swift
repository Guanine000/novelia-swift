import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Per-stage pipeline timings + peak memory footprint delta (phys_footprint).
struct LayoutMetrics {
    var stages: [String: TimeInterval] = [:]
    var peakFootprintDelta: Int64 = 0

    mutating func time<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let start = CACurrentMediaTime()
        let value = try body()
        stages[name] = (stages[name] ?? 0) + (CACurrentMediaTime() - start)
        return value
    }

    var total: TimeInterval {
        stages.values.reduce(0, +)
    }

    /// Adds another run's stage times to this one (a parse done elsewhere, say).
    mutating func add(_ other: LayoutMetrics) {
        for (name, elapsed) in other.stages {
            stages[name] = (stages[name] ?? 0) + elapsed
        }
        peakFootprintDelta = max(peakFootprintDelta, other.peakFootprintDelta)
    }

    mutating func add(stages other: [String: TimeInterval]) {
        for (name, elapsed) in other {
            stages[name] = (stages[name] ?? 0) + elapsed
        }
    }
}

/// Public entry point. `html` is the chapter's XHTML (inline `<style>` blocks are
/// extracted automatically); `cssTexts` is external stylesheet text the caller
/// already loaded (EPUB resource loading stays on the caller side, reusing
/// EPUBStyleResolver later — one data path, no parallel cache).
///
/// Phase 1.5: builds `sourceText` (collapsed, document-ordered) alongside the
/// box tree; every fragment carries a `sourceRange` into it. `imageLoader`
/// resolves `<img>` sources (tests use local files; no network).
final class BrowserLayoutDocument {

    private let input: CSSFrontendInput
    private let config: BrowserLayoutConfig
    private let imageLoader: (String) -> PlatformImage?
    private let frontend: CSSFrontend
    /// A style tree already built for `config` by a chapter evaluation; the
    /// frontend is not run again for it.
    private let preparedFrontend: PreparedFrontend?

    /// The frontend's output together with the stage times that produced it.
    struct PreparedFrontend {
        let result: CSSFrontendResult
        let stages: [String: TimeInterval]
    }

    /// The collapsed source text of the last `renderPages` run.
    private(set) var lastSourceText = ""
    /// Element id → char offset of its first text in `lastSourceText`.
    private(set) var lastAnchorOffsets: [String: Int] = [:]
    /// nodeID → owning `<a href>` of the last `renderPages` run (Phase 3A).
    private(set) var lastLinkAnchors: [Int: LinkAnchorInfo] = [:]
    /// Metrics of the last `renderPages` run.
    private(set) var lastMetrics = LayoutMetrics()

    convenience init(
        html: String,
        cssTexts: [String],
        config: BrowserLayoutConfig,
        imageLoader: ((String) -> PlatformImage?)? = nil,
        frontend: CSSFrontend = LegacyCSSFrontend()
    ) {
        self.init(input: .currentCompatibility(html: html, cssTexts: cssTexts),
                  config: config, imageLoader: imageLoader, frontend: frontend)
    }

    init(
        input: CSSFrontendInput,
        config: BrowserLayoutConfig,
        imageLoader: ((String) -> PlatformImage?)? = nil,
        frontend: CSSFrontend = LegacyCSSFrontend(),
        preparedFrontend: PreparedFrontend? = nil
    ) {
        self.input = input
        self.config = config
        self.imageLoader = imageLoader ?? { _ in nil }
        self.frontend = frontend
        self.preparedFrontend = preparedFrontend
    }

    func renderPages(containerSize: CGSize, isolation: isolated (any Actor)? = #isolation) async throws -> [PageFragments] {
        let (pages, _) = try await renderPagesAndMeasure(containerSize: containerSize, isolation: isolation)
        return pages
    }

    /// The shared pipeline: CSS → style tree → box tree → block layout.
    /// Both batch pagination and `BrowserLayoutSession` consume this — one
    /// implementation, no parallel paths.
    func makeLayout(containerSize: CGSize) throws -> BrowserLayoutPipelineResult {
        var discarded = LayoutMetrics()
        return try makeLayout(containerSize: containerSize, metrics: &discarded, fragmentHeight: nil)
    }

    /// Paged counterpart used by batch and incremental pagination. Continuous
    /// scroll intentionally calls the public overload above so page-only image
    /// fit policy never changes its document geometry.
    func makeLayout(
        containerSize: CGSize,
        fragmentHeight: CGFloat
    ) throws -> BrowserLayoutPipelineResult {
        var discarded = LayoutMetrics()
        return try makeLayout(
            containerSize: containerSize,
            metrics: &discarded,
            fragmentHeight: fragmentHeight
        )
    }

    /// Per-stage timings go into `metrics`. The stage names are a contract:
    /// `BrowserLayoutPerfTests` asserts each one is present, so that "the new
    /// engine is slower" can be answered with a breakdown instead of a guess.
    /// Do not collapse these back into one span — that is what made the
    /// breakdown disappear once already.
    func makeLayout(
        containerSize: CGSize,
        metrics: inout LayoutMetrics,
        fragmentHeight: CGFloat? = nil,
        performLayout: Bool = true
    ) throws -> BrowserLayoutPipelineResult {
        let frontendResult: CSSFrontendResult
        if let preparedFrontend {
            metrics.add(stages: preparedFrontend.stages)
            frontendResult = preparedFrontend.result
        } else {
            frontendResult = try frontend.buildStyleTree(
                input: input,
                config: config,
                metrics: &metrics
            )
        }
        // The package's own frontend records no facts. A frontend injected for evaluation
        // records what it could not map; its style tree is then partial in ways layout cannot
        // see, so it is refused rather than laid out as if the dropped declarations were never
        // written.
        guard !frontendResult.capabilityFacts.blocksCutover else {
            throw BrowserLayoutError.unsupportedFrontendCapabilities
        }
        let semanticMedia = metrics.time("semanticMedia") {
            BrowserLayoutSemanticContent.prepareMedia(
                in: ExternalEmbeds.replacing(in: frontendResult.rootNode, requests: ExternalEmbeds.requestsByNode(
                    in: frontendResult.rootNode, sources: frontendResult.externalEmbedSources, config: config),
                    // `object-fit`, which centres a block formula, is horizontal only.
                    pictureSize: config.writingMode == .horizontal ? { [imageLoader] in imageLoader($0)?.size } : nil),
                renderWidth: config.renderWidth, mediaKinds: config.supportedMediaKinds, textColor: config.textColor,
                rootFontSize: config.rootFontSize,
                hasPicture: { [imageLoader] in imageLoader($0) != nil })
        }
        // What admission reports as laid out with less than its CSS asks is laid out as
        // blocks or in the flow here, never refused: a table past the layout's limits, a
        // positioned box the engine does not place.
        let laidOutRoot = PositionSupport.placingUnplaceableInFlow(
            TableSupport.flatteningTablesPastLimits(semanticMedia.root), writingMode: config.writingMode)
        let rootNode = LogicalFlow.styleTree(laidOutRoot, mode: config.writingMode)
        let linkAnchors = frontendResult.linkAnchors

        let contentWidth = max(1, containerSize.width - config.contentInsets.left - config.contentInsets.right)
        let contentHeight = max(1, containerSize.height - config.contentInsets.top - config.contentInsets.bottom)
        // Viewport units resolve against the laid-out coordinate system, which vertical layout
        // transposes (`LogicalFlow.style` swaps the units with the axes) — same base as
        // `containerWidth` below.
        let viewportWidth = config.writingMode == .horizontal ? contentWidth : contentHeight
        let viewportHeight = fragmentHeight ?? (config.writingMode == .horizontal ? contentHeight : contentWidth)
        var sourceText = SourceTextBuilder()
        var anchors: [String: Int] = [:]
        var shrinkingPieces: [BlockBox] = []
        var buildConfig = config
        buildConfig.layoutViewport = CGSize(width: viewportWidth, height: viewportHeight)
        let rootBox = metrics.time("boxTree") {
            BoxTreeBuilder.buildBlock(
                for: rootNode, config: buildConfig,
                sourceText: &sourceText, anchors: &anchors, shrinkingPieces: &shrinkingPieces,
                // Across the column in vertical text, on the axes layout runs on.
                containerWidth: config.writingMode == .horizontal ? nil : viewportWidth,
                imageLoader: { semanticMedia.images[$0] ?? self.imageLoader($0) }
            )
        }
        // The chapter's own text as the boxes hold it, before the client's text stands in for
        // any of it.
        let paragraphRanges = BrowserLayoutSemanticContent.paragraphRanges(in: rootBox)
        let pronunciationHints = metrics.time("pronunciation") {
            BrowserLayoutSemanticContent.pronunciationHints(root: rootNode, box: rootBox, sourceText: sourceText.text)
        }
        let textUnits = metrics.time("supplements") {
            BoxTreeBuilder.supplementing(rootBox, shrinkingPieces: shrinkingPieces, sourceText: sourceText.text,
                                         config: buildConfig)
        }
        RootElementBox.attach(frontendResult.rootElementStyle, to: rootBox, mode: config.writingMode)
        metrics.time("layout") {
            if performLayout { _ = BlockLayout.layOut(
                root: rootBox,
                containerWidth: RootElementBox.contentWidth(for: rootBox, pageWidth: viewportWidth,
                                                            rootFontSize: config.rootFontSize,
                                                            viewportHeight: viewportHeight),
                rootFontSize: config.rootFontSize,
                writingMode: .horizontal,
                textWritingMode: config.writingMode,
                sourceText: sourceText.text,
                fontResolver: config.fontResolver,
                cjkTypographyStyle: config.cjkTypographyStyle,
                fragmentHeight: fragmentHeight,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth
            )
            RootElementBox.addInsets(to: rootBox, pageWidth: viewportWidth, rootFontSize: config.rootFontSize,
                                     viewportHeight: viewportHeight) }
        }
        if let report = config.onDiagnostic {
            func trace(_ box: BlockBox) {
                for (index, line) in box.lines.enumerated() {
                    let fonts = line.runs.map { "\($0.font.fontName)@\($0.font.pointSize) ascent=\($0.font.ascender) descent=\($0.font.descender) source=\($0.sourceRange)" }.joined(separator:"; ")
                    report(CSSFrontendDiagnostic(stage:.style,stylesheet:nil,semanticPath:"node[\(box.debugNodeID)]/line[\(index)]",property:nil,
                        message:"box=\(box.frame) content=\(box.contentSize) margin=\(box.margins) padding=\(box.padding) x=\(line.contentX) baseline=\(line.baseline) height=\(line.height); \(fonts)"))
                }
                box.children.forEach(trace)
                box.inlineBlockBoxes.forEach(trace)
            }
            trace(rootBox)
        }
        return BrowserLayoutPipelineResult(
            rootBox: rootBox,
            sourceText: sourceText.text,
            pictureOffsets: sourceText.pictureOffsets,
            anchorOffsets: anchors,
            contentSize: CGSize(width: contentWidth, height: contentHeight),
            nodeCount: frontendResult.nodeCount,
            boxCount: BoxTreeBuilder.countBoxes(in: rootBox),
            footnotes: frontendResult.footnotes,
            linkAnchors: linkAnchors,
            mediaAttachments: semanticMedia.attachments,
            pronunciationHints: pronunciationHints,
            paragraphRanges: paragraphRanges,
            textUnits: textUnits
        )
    }

    struct BrowserLayoutPipelineResult {
        let rootBox: BlockBox
        let sourceText: String
        /// Where each picture's U+FFFC sits in `sourceText`, ascending.
        let pictureOffsets: [Int]
        let anchorOffsets: [String: Int]
        let contentSize: CGSize
        /// Style-tree node count (lifecycle accounting).
        let nodeCount: Int
        /// Block-box count (lifecycle accounting).
        let boxCount: Int
        /// 多看 popup footnotes found in the chapter (`noteID → text`).
        /// Collected here because this is the one place the chapter DOM is
        /// parsed; the ENGINE owns publishing them to `FootnoteStore`, so the
        /// layout layer stays free of reader state.
        let footnotes: [String: String]
        /// nodeID → owning `<a href>` (identity + EPUB semantics), for every
        /// node inside a link. Consumed by `LinkInteractionRegionSet`.
        let linkAnchors: [Int: LinkAnchorInfo]
        let mediaAttachments: [Int: EPUBMediaAttachment]
        let pronunciationHints: [TTSPronunciationHint]
        /// The chapter's paragraphs (`BrowserLayoutSemanticContent.paragraphRanges`), as the
        /// book's text is, whatever the client laid out with it.
        let paragraphRanges: [NSRange]
        /// The chapter's text units (`BrowserTextUnit`), as the paragraphs were split.
        let textUnits: [BrowserTextUnit]
    }

    typealias BrowserLayoutError = BrowserLayoutFailure

    /// 多看 popup-footnote payload: `<ol class="duokan-footnote-content">
    /// <li class="duokan-footnote-item" id="m1">…</li></ol>` at the chapter tail.
    /// Same shape `FootnoteStore` documents for the legacy path — an `li` with
    /// an id and a class containing "footnote".
    ///
    /// The block itself is NOT hidden: the publisher's stylesheet never sets
    /// `display: none` on it (a browser shows it, and the legacy engine renders
    /// it inline too). Only the marker tap changes — it opens the note in place
    /// instead of paging to the chapter tail.
    static func collectFootnotes(in document: Document) -> [String: String] {
        var map: [String: String] = [:]
        for item in (try? document.select("li[id]").array()) ?? [] {
            let classes = ((try? item.classNames().map { $0 }) ?? [])
            guard classes.contains(where: { $0.contains("footnote") }) else { continue }
            let id = (try? item.attr("id")) ?? ""
            guard !id.isEmpty else { continue }
            let text = ((try? item.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            map[id] = text
        }
        // EPUB 3 structural semantics (Phase 3A): a note body is whatever the
        // author tagged `epub:type="footnote|endnote|note"`, on any element —
        // `<aside epub:type="footnote" id="n1">` is the spec's own example and
        // carries no 多看 class at all. Read from the attribute, never from a
        // class name, so a `<a epub:type="noteref">` marker has a body to show.
        for item in (try? document.select("[id]").array()) ?? [] {
            let id = (try? item.attr("id")) ?? ""
            guard !id.isEmpty, map[id] == nil else { continue }
            let tokens = ((try? item.attr("epub:type")) ?? "")
                .lowercased()
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
                .map(String.init)
            guard tokens.contains("footnote") || tokens.contains("endnote")
                    || tokens.contains("note") || tokens.contains("rearnote")
            else { continue }
            let text = ((try? item.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            map[id] = text
        }
        return map
    }

    /// The root box's authored background-image style, if any.
    /// The root box's authored background (color + image style), if any.
    /// html/body background propagates to the page CANVAS, not the content
    /// bounds (Phase 2C).
    struct RootBackground {
        var color: PlatformColor?
        var image: BackgroundImageStyle?
        /// The root box's font size: what an `em` in the image's size or
        /// position measures.
        var fontSize: CGFloat = 0

        /// Where the image goes on a canvas of `canvas` — the page, which CSS
        /// makes the root background's positioning and painting area. Every
        /// place that paints a page background resolves it here. nil when
        /// there is no image or nothing of it to paint.
        func tiling(for imageSize: CGSize, canvas: CGSize, rootFontSize: CGFloat) -> BackgroundTiling? {
            guard let image else { return nil }
            return BackgroundImageGeometry.tiling(for: imageSize, style: image, area: CGRect(origin: .zero, size: canvas),
                                                  emBase: fontSize, remBase: rootFontSize)
        }
    }

    static func bodyBackground(rootBox: BlockBox) -> RootBackground {
        // The root box IS html/body: its own background-color and
        // background-image. The reader theme color (config) is NOT authored
        // and must not be treated as the page background source.
        let style = RootElementBox.canvasStyle(for: rootBox)
        return RootBackground(color: style.backgroundColor, image: style.backgroundImage, fontSize: style.fontSize)
    }

    /// The fragment that paints a page background image over `canvas`.
    static func backgroundFragment(_ background: RootBackground, image: PlatformImage, canvas: CGSize,
                                   config: BrowserLayoutConfig) -> ImageFragment? {
        guard let style = background.image,
              let tiling = background.tiling(for: image.size, canvas: canvas, rootFontSize: config.rootFontSize) else { return nil }
        var fragment = ImageFragment(
            source: style.source, image: image, sourceRange: NSRange(location: 0, length: 0),
            nodeID: -1, linkTarget: nil, writingMode: config.writingMode,
            rect: PageLocalRect(rawValue: tiling.tile), documentRect: DocumentRect(rawValue: tiling.tile),
            alt: nil, isBackgroundPaint: true)
        fragment.tiling = tiling
        return fragment
    }

    /// Runs the full pipeline and records per-stage timing + peak memory.
    func renderPagesAndMeasure(containerSize: CGSize, isolation: isolated (any Actor)? = #isolation) async throws -> (pages: [PageFragments], metrics: LayoutMetrics) {
        var metrics = LayoutMetrics()
        let startFootprint = MemoryStats.currentFootprint()
        var peakFootprint = startFootprint

        // Sub-stages are recorded individually; wrapping them in an outer span
        // as well would double-count them in `total`.
        let pipeline = try makeLayout(
            containerSize: containerSize,
            metrics: &metrics,
            fragmentHeight: max(
                1,
                config.writingMode == .horizontal
                    ? containerSize.height - config.contentInsets.top - config.contentInsets.bottom
                    : containerSize.width - config.contentInsets.left - config.contentInsets.right
            )
        )
        peakFootprint = max(peakFootprint, MemoryStats.currentFootprint())

        var pages: [PageFragments] = []
        if !pipeline.rootBox.lines.isEmpty || !pipeline.rootBox.children.isEmpty {
            pages = metrics.time("fragment") {
                let pageSize = LogicalFlow.size(containerSize, mode: config.writingMode)
                return PageFragmentation.fragment(
                    box: pipeline.rootBox,
                    pageSize: pageSize,
                    contentInsets: LogicalFlow.pageInsets(config, pageSize: pageSize, root: pipeline.rootBox),
                    bottomJustify: config.pagesBottomJustify,
                    honorsPageBreaks: config.honorsPageBreaks
                )
            }
        }
        pages = pages.map { BoxBackgroundLayer.resolvingImages(LogicalFlow.page($0, mode: config.writingMode,
            documentBlockExtent: LogicalFlow.documentExtent(pipeline.rootBox)),
            imageLoader: imageLoader, remBase: config.rootFontSize) }
        // Authored html/body background (paint-only): resolved through the
        // same imageLoader as <img>; injected as a FULL-CANVAS fragment at the
        // FRONT of EVERY page (cover/center semantics resolved below). The
        // canvas equals the actual page viewport — never the content bounds.
        // The background-color fills the canvas; the image draws over it.
        let background = Self.bodyBackground(rootBox: pipeline.rootBox)
        if background.color != nil || background.image != nil {
            let canvas = PageLocalRect(rawValue: CGRect(origin: .zero, size: containerSize))
            let backgroundColor = background.color ?? config.backgroundColor
            for (index, page) in pages.enumerated() {
                var fragments: [Fragment] = []
                fragments.append(.fill(FillFragment(
                    rect: canvas,
                    documentRect: DocumentRect(rawValue: CGRect(origin: .zero, size: containerSize)),
                    color: backgroundColor,
                    cornerRadius: 0,
                    borderTop: .zero, borderBottom: .zero, borderLeft: .zero, borderRight: .zero,
                    nodeID: -1,
                    writingMode: config.writingMode,
                    isBackgroundPaint: true
                )))
                if let bg = background.image, let image = imageLoader(bg.source),
                   let fragment = Self.backgroundFragment(background, image: image, canvas: containerSize, config: config) {
                    fragments.append(.image(fragment))
                }
                fragments.append(contentsOf: page.fragments)
                pages[index] = PageFragments(index: page.index, pageRect: page.pageRect, fragments: fragments)
            }
        }
        peakFootprint = max(peakFootprint, MemoryStats.currentFootprint())

        lastSourceText = pipeline.sourceText
        lastAnchorOffsets = pipeline.anchorOffsets
        lastLinkAnchors = pipeline.linkAnchors
        metrics.peakFootprintDelta = peakFootprint - startFootprint
        lastMetrics = metrics
        return (pages, metrics)
    }

    // MARK: - Output helpers

    /// Human-readable fragment tree dump for one chapter layout.
    func dumpFragments(_ pages: [PageFragments]) -> String {
        var lines: [String] = ["sourceText(\(lastSourceText.count)): \(lastSourceText.debugDescription)"]
        for page in pages {
            lines.append("page[\(page.index)] rect=\(page.pageRect)")
            dumpFragments(page.fragments, indent: "  ", into: &lines)
        }
        return lines.joined(separator: "\n")
    }

    private func dumpFragments(_ fragments: [Fragment], indent: String, into lines: inout [String]) {
        for fragment in fragments {
            switch fragment {
            case .text(let t):
                let text = t.renderedTextOverride ?? slice(lastSourceText, t.sourceRange)
                lines.append("\(indent)text node=\(t.nodeID) range=\(t.sourceRange) link=\(t.linkTarget ?? "-") \(t.rect) \"\(text)\"")
            case .fill(let f):
                lines.append("\(indent)fill node=\(f.nodeID) \(f.rect) \(f.color)")
            case .image(let i):
                lines.append("\(indent)image node=\(i.nodeID) \(i.rect) src=\(i.source)")
            case .group(let children):
                lines.append("\(indent)group")
                dumpFragments(children, indent: indent + "  ", into: &lines)
            }
        }
    }

    private func slice(_ sourceText: String, _ range: NSRange) -> String {
        guard !sourceText.isEmpty, range.length > 0 else { return "" }
        let ns = sourceText as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return "" }
        return ns.substring(with: range)
    }

}

/// phys_footprint sampling via task_info — the metric for "peak memory".
enum MemoryStats {
    static func currentFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }
}

/// Per-artifact-type memory accounting for Phase 2B lifecycle verification.
/// `record` adds retained bytes, `release` subtracts them — the live snapshot
/// shows what is CURRENTLY retained per type (not just peaks). Estimates are
/// documented approximations; the goal is proving no monotonic growth, not
/// byte-exact accounting.
public enum MemoryTracker {
    public enum ArtifactType: String, CaseIterable {
        case domStyleTree      // DOM + ComputedStyleNode
        case layoutBoxTree
        case fragmentTree
        case ctLineRun         // CoreText line/run objects during shaping
        case displayList
        case decodedImage
        case snapshotBitmap
    }

    private static let lock = NSLock()
    // Protected by lock for all access.
    private nonisolated(unsafe) static var retained: [ArtifactType: Int64] = [:]
    // Protected by lock for all access.
    private nonisolated(unsafe) static var created: [ArtifactType: Int64] = [:]
    // Protected by lock for all access.
    private nonisolated(unsafe) static var released: [ArtifactType: Int64] = [:]

    public static func record(_ type: ArtifactType, bytes: Int64) {
        lock.lock()
        retained[type, default: 0] += bytes
        created[type, default: 0] += 1
        lock.unlock()
    }

    public static func release(_ type: ArtifactType, bytes: Int64) {
        lock.lock()
        retained[type, default: 0] = max(0, retained[type, default: 0] - bytes)
        released[type, default: 0] += 1
        lock.unlock()
    }

    public static func reset() {
        lock.lock()
        retained.removeAll()
        created.removeAll()
        released.removeAll()
        lock.unlock()
    }

    /// Current retained bytes per type.
    public static var snapshot: [ArtifactType: Int64] {
        lock.lock()
        defer { lock.unlock() }
        return retained
    }

    public static func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return ArtifactType.allCases
            .map { "\($0.rawValue): \(retained[$0] ?? 0)B (created \(created[$0] ?? 0), released \(released[$0] ?? 0))" }
            .joined(separator: ", ")
    }
}
