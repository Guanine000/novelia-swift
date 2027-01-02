import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// A replaced element (Phase 1.5: images only). `usedSize` is the final laid-out
/// size after CSS width/height/max-width resolution; intrinsic aspect is preserved.
struct AtomicInline {
    let source: String
    let image: PlatformImage
    let usedSize: CGSize
    /// DOM identity of the replaced element.
    ///
    /// An INLINE image is emitted as a `LineRun`, which carries its own
    /// nodeID/linkTarget, so these duplicate it. A BLOCK-level image has no run:
    /// it becomes `BlockBox.imageAttachment`, and the attachment is the only
    /// thing the page walker sees. Without them, `<a href="…"><img
    /// style="display:block"></a>` reached the page as an image with no link at
    /// all — which is why an illustration wrapped in an anchor rendered but
    /// could not be tapped.
    let nodeID: Int
    let linkTarget: String?
    /// How far an inline image reaches below its line's baseline. Zero sets its
    /// bottom on the baseline (CSS 2.1 §10.8.1). In vertical writing it is half its
    /// block size: WebKit centres an image on the column's central baseline
    /// (measured, WKWebView iOS 26.5, the app's fixture S005a).
    let descent: CGFloat

    init(
        source: String,
        image: PlatformImage,
        usedSize: CGSize,
        nodeID: Int = -1,
        linkTarget: String? = nil,
        descent: CGFloat = 0
    ) {
        self.source = source
        self.image = image
        self.usedSize = usedSize
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.descent = descent
    }
}

/// One run of inline content inside a line box. `sourceRange` points into the
/// chapter's `sourceText` (see `BrowserLayoutDocument`) — concatenating line-run
/// ranges in document order reassembles the visible text.
/// Non-inherited paint/edge ownership survives flattening nested inline nodes.
struct InlineDecoration {
    let nodeID: Int
    let style: ComputedStyle
    let sourceRange: NSRange
}

struct InlineLineDecoration {
    /// X is relative to line.contentX; Y is relative to the block content top.
    var rect: CGRect
    let owner: InlineDecoration
    let paintsStartEdge: Bool
    let paintsEndEdge: Bool
}

struct LineRun {
    var sourceRange: NSRange
    var shapedRange: NSRange?
    var x: CGFloat                    // left edge of the run within the line's content box
    var width: CGFloat
    let style: ComputedStyle
    let font: PlatformFont
    let nodeID: Int
    let linkTarget: String?
    let atomic: AtomicInline?         // non-nil = replaced element run (image)
    let ruby: RubyBox?
    let combined: CombinedUprightBox?
    /// An inline-block (CSS 2.1 §9.2.2): the run is the laid-out box, placed
    /// whole on this line. Its `sourceRange` spans the box's own content.
    let inlineBlock: BlockBox?
    var inlineDecorations: [InlineDecoration] = []
    /// `true` for an inline box's start edge, `false` for its end edge (`InlineRun.decorationEdge`).
    var decorationEdge: Bool? = nil
    var isDecorationEdge: Bool { decorationEdge != nil }
    /// What a generated run draws; its `sourceRange` is empty.
    var generatedText: String? = nil
    /// The run is text the client added (`BrowserTextSupplement`), not the book's.
    var isAddedText = false
    /// The text decorations a text run draws (`TextDecorationLayout`).
    var textDecorations: [TextDecorationPaint] = []
    /// The emphasis marks a text run, or a ruby's base, draws (`TextEmphasisLayout`).
    var textEmphasis: TextEmphasisPaint? = nil

    init(
        sourceRange: NSRange,
        shapedRange: NSRange? = nil,
        x: CGFloat,
        width: CGFloat,
        style: ComputedStyle,
        font: PlatformFont,
        nodeID: Int,
        linkTarget: String?,
        atomic: AtomicInline?,
        ruby: RubyBox? = nil,
        combined: CombinedUprightBox? = nil,
        inlineBlock: BlockBox? = nil
    ) {
        self.sourceRange = sourceRange
        self.shapedRange = shapedRange ?? sourceRange
        self.x = x
        self.width = width
        self.style = style
        self.font = font
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.atomic = atomic
        self.ruby = ruby
        self.combined = combined
        self.inlineBlock = inlineBlock
    }

    /// One unbreakable unit on its line rather than a slice of shaped text.
    var isAtomicUnit: Bool { atomic != nil || ruby != nil || combined != nil || inlineBlock != nil }

    /// Leaves out the first `count` characters of the run's text, `advance` wide.
    /// In place, where a run built anew copies all of it (`InlineLayout.TrimFacts`).
    /// `object-fit`, read in a function of its own: an unoptimized build copies the
    /// whole style into the frame of whatever function reads `style.` directly.
    var styleObjectFit: CSSObjectFit { style.objectFit }

    mutating func dropLeading(_ count: Int, advance: CGFloat) {
        sourceRange = NSRange(location: sourceRange.location + count, length: sourceRange.length - count)
        shapedRange = shapedRange.map { NSRange(location: $0.location + count, length: max(0, $0.length - count)) }
            ?? sourceRange
        x += advance
        width -= advance
    }

    /// Leaves out the last `count` characters of the run's text, `advance` wide.
    mutating func dropTrailing(_ count: Int, advance: CGFloat) {
        sourceRange = NSRange(location: sourceRange.location, length: sourceRange.length - count)
        shapedRange = shapedRange.map { NSRange(location: $0.location, length: max(0, $0.length - count)) }
            ?? sourceRange
        width -= advance
    }
}

struct LayoutLine {
    let runs: [LineRun]
    let height: CGFloat               // line-box height (line-height or ascent+descent)
    let ascent: CGFloat
    let descent: CGFloat
    let top: CGFloat                  // line-box top within the box's content box
    let baseline: CGFloat             // baseline Y within the box's content box
    let contentX: CGFloat             // left edge of the line content within the box's content box
    /// The shaped line covering this line's full (untrimmed) range, retained
    /// for precise string-index → typographic-offset mapping (kerning,
    /// ligatures, RTL, emoji clusters). Nil when unavailable.
    let ctLine: CTLine?
    var inlineDecorations: [InlineLineDecoration] = []
    /// The list markers sitting on this line: on its formatting context's first
    /// line only, and two when a nested list starts its parent item.
    var listMarkers: [PlacedListMarker] = []
}

enum BlockBoxType {
    case block
    case anonymous
}

/// A block box. `frame` is the border-box, origin relative to its parent's content box.
/// `contentSize` is the content box. Margin collapsing between siblings/parents is applied
/// during layout in `BlockLayout`.
final class BlockBox {
    /// Computed at cascade time; TableLayout adjusts a cell's padding-top when
    /// its content is middle/bottom aligned within a taller row.
    var style: ComputedStyle
    let boxType: BlockBoxType
    var children: [BlockBox]
    /// Post-layout output. This must remain empty after BoxTreeBuilder and is
    /// populated only by BlockLayout through InlineLayout. PageWalker consumes
    /// it only after BlockLayout has completed the tree.
    var lines: [LayoutLine]
    /// Immutable inline-formatting input after BoxTreeBuilder completes.
    var inlineRuns: [InlineRun] = []
    /// Whether this internal inline formatting context consumes its DOM block
    /// container's first formatted line. Mixed inline/block content can create
    /// multiple internal boxes; only the first visible group owns text-indent.
    /// This is ownership metadata only — BoxTreeBuilder never shapes content.
    var ownsFirstFormattedLine: Bool
    /// Non-nil when this box IS a replaced element (block-level image).
    var imageAttachment: AtomicInline? = nil
    /// That image's one U+FFFC in the chapter's source text, as an inline image's run has.
    var imageSourceRange = NSRange(location: 0, length: 0)
    /// The containing block's definite height that image's percentage height resolves
    /// against (`BlockLayout.definiteContentHeight`), kept from when its parent sized it:
    /// the image sizes itself again when it is laid out, without its parent at hand.
    var imageContainingHeight: CGFloat? = nil
    /// Where the box's content runs to past its border box, down from the border box's
    /// top, when it does: a `height` or `max-height` holds the box shorter than what it
    /// holds, or a child's content runs past it. Pagination gathers what that content
    /// overlaps (`PageWalker.nextStep`), and the document's extent takes it in
    /// (`LogicalFlow.documentExtent`). Set each time `BlockLayout` lays the box out.
    var overflowBlockEnd: CGFloat? = nil
    /// Whether the box's own content runs past it, a `height` or `max-height` holding it
    /// shorter (`BlockLayout`): where pagination starts gathering (`PageWalker.nextStep`).
    /// A box whose overflow is only a child's is not.
    var holdsOverflow = false
    /// Whether `max-height` held the box shorter than its content (`BlockLayout`).
    var heightHeldByMaximum = false
    /// Border-box rect in PARENT content-local coordinates (Phase 2C contract).
    var frame: ParentLocalRect = .zero
    var contentSize = CGSize.zero
    var margins = EdgeSizes.zero
    var padding = EdgeSizes.zero
    var borders = EdgeSizes.zero
    /// Logical block-axis origin within the parent's content box (Phase 3A).
    /// For horizontal this equals frame.minY; for vertical-rl it is the
    /// distance from the parent's block-start (right edge).
    var logicalBlockOrigin: CGFloat = 0
    /// Logical inline-axis origin within the parent's content box (Phase 3A).
    var logicalInlineOrigin: CGFloat = 0
    /// DOM identity for diagnostics (tag/class/id). Layout never reads these; the tag is
    /// what a paragraph offered to the client says it is (`BrowserParagraph.tag`).
    var debugTag: String = ""
    var debugClasses: [String] = []
    var debugID: String?
    /// Debug-only: the owning style-node id (fragment nodeID correlation).
    var debugNodeID: Int = -1
    /// Debug-only: weak parent link for ancestry walks (never used by layout).
    weak var parentBox: BlockBox?
    /// Debug-only: cached document-absolute origin (set by diagnostics).
    var documentOrigin: CGPoint = .zero
    /// Table-only layout inputs, written by BoxTreeBuilder: on the table box,
    /// per-column max-content widths (border-box basis, colspan deficits
    /// already distributed); on a cell box, its column span.
    var tableColumnMaxContent: [CGFloat]? = nil
    /// On the table box, beside `tableColumnMaxContent`: what sized each
    /// column, a cell's or a column element's `width` or its content
    /// (`TableLayout.distribute`).
    var tableColumnKinds: [TableColumnKind] = []
    var tableColspan: Int = 1
    /// On a cell: the rows it spans, its row group's end the furthest
    /// (`BoxTreeBuilder.assignTableGrid`), and the first column it covers.
    var tableRowspan: Int = 1
    var tableColumnIndex: Int = 0
    /// On a row that starts rows tied together by cells spanning them: how many
    /// rows they are, and their height with the spacing between them. Paging
    /// moves them as one (`PageFragmentation`). Written by `TableLayout`.
    var tableBandRows: Int = 1
    var tableBandHeight: CGFloat = 0
    /// On the table box: the column elements' styles, per column
    /// (`<colgroup>`/`<col>`, CSS 2.1 §17.3). Their backgrounds paint under
    /// the cells (`tableUnderlays`).
    var tableColumnStyles = TableColumnStyles()
    /// On a cell: the styles whose backgrounds paint under it, bottom first —
    /// its first column's group and column, its row group and its row (CSS 2.1
    /// §17.5.1, as WebKit paints them: each over the whole cell, so the spacing
    /// between cells shows only the table's). Written by `TableLayout`.
    var tableUnderlays: [ComputedStyle] = []
    /// On a row or row group with a background: its style, whose background its
    /// cells paint under themselves (`tableUnderlays`). The box paints none.
    var tablePartBackground: [ComputedStyle] = []
    /// The anonymous box around a table with captions (CSS 2.1 §17.4): it takes
    /// the table's margins and holds the captions and the table box, which
    /// keeps its borders, padding and background.
    var isTableWrapper = false
    /// On the wrapper: the table's own width and limits and its captions'
    /// narrowest, decided against the containing block it is laid out in
    /// (`TableWrapperSizing.widths`).
    var tableWrapperSizing: TableWrapperSizing? = nil
    /// On a table box: its first row's baseline from its border-box top, nil
    /// when that row has no content (`TableLayout`). An inline-table sits on
    /// it (CSS 2.1 §10.8.1).
    var tableFirstRowBaseline: CGFloat? = nil
    /// In a `border-collapse: collapse` table: what this box paints for
    /// borders instead of its own (`CollapsedTableBorders`). A cell paints the
    /// grid edges it owns at their full width; the table, rows and row groups
    /// paint none. The box's `borders` hold half of each edge, which is what
    /// the collapsing model gives the cell for layout.
    var collapsedBorders: CollapsedTableBorders.Painted? = nil
    /// A row's or row group's own borders, kept for the collapsing model:
    /// the box's style loses them, as they take no room in the row.
    var tableOwnBorders: CollapsedTableBorders.Sides? = nil
    /// Markers whose list items' first formatted line is this box's first
    /// line (`ListMarker.anchor`), outermost item first. Box tree input, like
    /// `inlineRuns`.
    var listMarkers: [ListMarker] = []
    /// This list item's own marker when no line takes it: an empty item, or
    /// one whose content starts with a table or a block image.
    var unanchoredListMarker: ListMarker? = nil
    /// On a list item with a marker: the floats already placed when BlockLayout
    /// entered it, and its content box's inline range, both in its float
    /// context's coordinates. Only these floats push its marker.
    var floatsBeforeListItem: (floats: [ActiveFloat], inlineRange: Range<CGFloat>)? = nil
    /// This box is an inline-block's content, laid out on its parent's line
    /// (`InlineRun.inlineBlock`) instead of in the parent's block flow.
    var isInlineBlock = false
    /// An auto-width inline-block's max-content width (content box), measured
    /// by BoxTreeBuilder, which has the fonts. BlockLayout clamps it to the
    /// containing block it is laid out in (shrink-to-fit, CSS 2.1 §10.3.9).
    var shrinkToFitContentWidth: CGFloat? = nil
    /// What the client paints for this box (`BrowserParagraphPiece.decoration`): its fill
    /// comes out of layout whether or not the box has a background.
    var hostDecoration: BrowserHostDecoration? = nil
    /// A paragraph the client split into pieces (`ParagraphSegmentation`): still one
    /// paragraph to selection and speech (`BrowserLayoutSemanticContent.paragraphRanges`).
    var isSplitParagraph = false

    /// On the root box: the `<html>` element's style, on the canonical axes,
    /// when that element gives itself a box (`RootElementBox`).
    var rootElementStyle: ComputedStyle? = nil
    /// On a flex item (a child of a flex container's box): what `FlexLayout`
    /// sizes it from. nil on every other box.
    var flexItem: FlexItemState? = nil

    var isFloated: Bool { style.isFloated }

    /// Placed by its insets against this box's parent, out of the flow.
    var isAbsolutelyPositioned: Bool { style.isAbsolutelyPositioned }

    /// Floats and absolutely positioned boxes: no part of the block flow.
    var isOutOfFlow: Bool { isFloated || isAbsolutelyPositioned }

    init(
        style: ComputedStyle,
        boxType: BlockBoxType = .block,
        children: [BlockBox] = [],
        lines: [LayoutLine] = [],
        inlineRuns: [InlineRun] = [],
        ownsFirstFormattedLine: Bool = true
    ) {
        self.style = style
        self.boxType = boxType
        self.children = children
        self.lines = lines
        self.inlineRuns = inlineRuns
        self.ownsFirstFormattedLine = ownsFirstFormattedLine
    }

    /// Border-box width (content + padding + border).
    var borderBoxWidth: CGFloat { padding.horizontal + borders.horizontal + contentSize.width }

    /// The inline-blocks on this box's lines, for walks that must reach every
    /// box: they are not in `children`.
    var inlineBlockBoxes: [BlockBox] { inlineRuns.compactMap(\.inlineBlock) }

    /// The baseline of the last in-flow line box inside this box, from its
    /// border-box top; nil when there is none. An inline-block sits on it
    /// (CSS 2.1 §10.8.1).
    var lastLineBaseline: CGFloat? {
        let inset = borders.top + padding.top
        if let line = lines.last { return inset + line.baseline }
        for child in children.reversed() where !child.isOutOfFlow {
            if let baseline = child.lastLineBaseline { return inset + child.frame.minY + baseline }
        }
        return nil
    }

    /// The baseline of the first in-flow line box or table row inside this
    /// box, whichever comes first (a cell's, CSS 2.1 §17.5.3), from its
    /// border-box top; nil when there is none. A table in it gives its first
    /// row's, not that of the lines in its first cell.
    var firstLineBaseline: CGFloat? {
        let inset = borders.top + padding.top
        if let line = lines.first { return inset + line.baseline }
        for child in children where !child.isOutOfFlow {
            let baseline = child.styleIsTable || child.isTableWrapper ? child.inlineTableBaseline : child.firstLineBaseline
            if let baseline { return inset + child.frame.minY + baseline }
        }
        return nil
    }

    /// A table's baseline on a line: its first row's, through the wrapper of
    /// a table with captions.
    private var inlineTableBaseline: CGFloat? {
        guard isTableWrapper else { return tableFirstRowBaseline }
        guard let table = children.first(where: \.styleIsTable), let baseline = table.tableFirstRowBaseline else { return nil }
        return borders.top + padding.top + table.frame.minY + baseline
    }

    /// A laid-out inline-block as an atomic inline: its margin box, split at
    /// the baseline it puts on its line. With no line box inside, the bottom
    /// margin edge is the baseline (§10.8.1). A `vertical-align` shift raises
    /// the box. Line shaping and painting both read this, so the box is drawn
    /// exactly where the line made room for it.
    func atomicInlineMetrics(verticalAlignOffset: CGFloat) -> (width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        let height = margins.top + frame.height + margins.bottom
        let baseline = styleIsTable ? inlineTableBaseline : lastLineBaseline
        let ascent = baseline.map { margins.top + $0 } ?? height
        return (max(0, margins.left + frame.width + margins.right),
                ascent + verticalAlignOffset, height - ascent - verticalAlignOffset)
    }
}

/// A flex item's layout inputs and where its line is.
///
/// `FlexLayout` writes the used width, margins and paddings into the box's
/// style before laying the box out as a block, so the style the cascade
/// computed is kept here and every layout starts from it again.
final class FlexItemState {
    let authored: ComputedStyle
    /// The content box's max-content width, measured by BoxTreeBuilder, which
    /// has the fonts. A picture's is its used width, resolved at layout.
    let maxContentWidth: CGFloat
    /// On the first item of a flex line that holds several: the line's box in
    /// the container's content box. The page walker moves such a line to the
    /// next page whole, as its items sit side by side.
    var lineRect: CGRect? = nil
    /// Beside `lineRect`: how many items the line holds, this one included.
    var lineItemCount = 1

    init(authored: ComputedStyle, maxContentWidth: CGFloat) {
        self.authored = authored
        self.maxContentWidth = maxContentWidth
    }
}

struct LayoutContext {
    let rootFontSize: CGFloat
    let percentBase: CGFloat
    /// Resolution bases for `vh`/`vw` units; nil resolves them to the
    /// property's initial value (they never guess a geometry).
    var viewportHeight: CGFloat? = nil
    var viewportWidth: CGFloat? = nil
    init(rootFontSize: CGFloat, percentBase: CGFloat, viewportHeight: CGFloat? = nil, viewportWidth: CGFloat? = nil) {
        self.rootFontSize = rootFontSize
        self.percentBase = percentBase
        self.viewportHeight = viewportHeight
        self.viewportWidth = viewportWidth
    }
}

/// Single fields of a box's style, for `BlockLayout.layOut`. A `ComputedStyle` is over a
/// kilobyte and an unoptimized build copies it whole onto the caller's stack for every
/// `box.style.x`; `layOut` recurses once per level of nesting on threads with a 512 KB
/// stack, and two dozen such reads cost it 25 KB a level. Read through these, the copy
/// lives in the accessor's frame and is gone when it returns.
extension BlockBox {
    var styleIsTable: Bool { style.display == .table }
    var styleIsFlexContainer: Bool { style.isFlexContainer }
    /// A table row holding more than one cell.
    var isRowOfSeveralCells: Bool { children.count > 1 && style.display == .tableRow }
    var styleIsListItem: Bool { style.isListItem }
    var styleClear: CSSClear { style.cssClear }
    var styleBreaksPageBefore: Bool { style.breaksPageBefore }
    var styleBreaksPageAfter: Bool { style.breaksPageAfter }
    var styleFloat: CSSFloat { style.cssFloat }
    var styleTextIndent: CSSTextIndent { style.textIndent }
    var styleFontSize: CGFloat { style.fontSize }
    var styleLineHeight: CGFloat? { style.lineHeight }
    var styleHeight: CSSLength { style.height }
    var styleMinHeight: CSSLength? { style.minHeight }
    var styleParagraphSpacing: CGFloat { style.configParagraphSpacing }
    var styleBoxSizingBorderBox: Bool { style.boxSizingBorderBox }
    /// A block-level picture in horizontal writing. A call, so `layOut` keeps no copy of
    /// the attachment in its frame.
    @inline(never)
    func isHorizontalReplacedBlock(_ writingMode: ReaderWritingMode) -> Bool {
        writingMode == .horizontal && imageAttachment != nil
    }
    var styleObjectFit: CSSObjectFit { style.objectFit }
    var styleIsRightToLeft: Bool { style.isRightToLeft }
}
