import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// The existing line/fragment walker stores (inline, block) in CGPoint's (x, y)
/// slots. Keep those slots canonical until emission, including for vertical-rl.
/// CSS dimensions/edges are physical and are mapped once before box construction.
/// This adapter changes axes, not the block, line breaking or pagination algorithm.
enum LogicalFlow {
    static func size(_ physical: CGSize, mode: ReaderWritingMode) -> CGSize {
        mode == .horizontal ? physical : CGSize(width: physical.height, height: physical.width)
    }

    static func insets(_ physical: PlatformEdgeInsets, mode: ReaderWritingMode) -> PlatformEdgeInsets {
        mode == .horizontal ? physical : PlatformEdgeInsets(top: physical.right, left: physical.top,
                                                     bottom: physical.left, right: physical.bottom)
    }

    static func styleTree(_ node: ComputedStyleNode, mode: ReaderWritingMode) -> ComputedStyleNode {
        guard mode == .verticalRTL else { return node }
        return ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style(node.style, mode: mode),
            children: node.children.map {
                if case .element(let child) = $0 { return .element(styleTree(child, mode: mode)) }
                return $0
            }, nodeID: node.nodeID, linkTarget: node.linkTarget, anchorID: node.anchorID,
            listItemOrdinal: node.listItemOrdinal)
    }

    /// `physical`'s box properties on the canonical axes: inline in the width
    /// and left/right slots, block in the height and top/bottom ones. A viewport unit
    /// turns with its axis: a physical `50vh` is half the canonical viewport's width.
    @inline(never)
    static func style(_ physical: ComputedStyle, mode: ReaderWritingMode) -> ComputedStyle {
        guard mode == .verticalRTL else { return physical }
        var s = physical
        let p = s
        s.width = p.height.turned; s.height = p.width.turned
        s.maxWidth = p.maxHeight?.turned; s.maxHeight = p.maxWidth?.turned
        s.minWidth = p.minHeight?.turned; s.minHeight = p.minWidth?.turned
        s.marginTop = p.marginRight.turned; s.marginRight = p.marginBottom.turned
        s.marginBottom = p.marginLeft.turned; s.marginLeft = p.marginTop.turned
        s.paddingTop = p.paddingRight.turned; s.paddingRight = p.paddingBottom.turned
        s.paddingBottom = p.paddingLeft.turned; s.paddingLeft = p.paddingTop.turned
        // Insets map as margins do (`PositionSupport`).
        if p.insetTop != nil || p.insetRight != nil || p.insetBottom != nil || p.insetLeft != nil {
            s.insetTop = p.insetRight?.turned; s.insetRight = p.insetBottom?.turned
            s.insetBottom = p.insetLeft?.turned; s.insetLeft = p.insetTop?.turned
        }
        // Logical already: the indent, the gaps and the basis keep their slots.
        if case .length(let indent) = p.textIndent { s.textIndent = .length(indent.turned) }
        if p.flex != FlexProperties() {
            var flex = p.flex
            flex.rowGap = flex.rowGap?.turned; flex.columnGap = flex.columnGap?.turned
            flex.basis = flex.basis?.turned
            s.flex = flex
        }
        // `border-spacing` keeps its slots: WKWebView (iOS 27.2) takes its first length
        // along the inline axis and its second along the block axis, in vertical text too.
        // Only the viewport units in them turn, as in every other length.
        s.borderSpacingHorizontal = p.borderSpacingHorizontal?.turned
        s.borderSpacingVertical = p.borderSpacingVertical?.turned
        s.borderTopWidth = p.borderRightWidth; s.borderRightWidth = p.borderBottomWidth
        s.borderBottomWidth = p.borderLeftWidth; s.borderLeftWidth = p.borderTopWidth
        s.borderTopStyle = p.borderRightStyle; s.borderRightStyle = p.borderBottomStyle
        s.borderBottomStyle = p.borderLeftStyle; s.borderLeftStyle = p.borderTopStyle
        s.borderTopColor = p.borderRightColor; s.borderRightColor = p.borderBottomColor
        s.borderBottomColor = p.borderLeftColor; s.borderLeftColor = p.borderTopColor
        return s
    }

    /// The document's block extent: the root's margin box, and content that runs past it
    /// (`BlockBox.overflowBlockEnd`), which pages hold too.
    static func documentExtent(_ root: BlockBox) -> CGFloat {
        max(0, max(root.frame.height, root.overflowBlockEnd ?? 0) + root.margins.top + root.margins.bottom)
    }

    /// The paged walker's logical insets for `config` on a page of `pageSize` (logical):
    /// the reader's, plus, for a chapter that asks to be centred and fits the page, what
    /// sets its painted content (`paintedExtent`) in the middle of the page's block extent
    /// (`BrowserLayoutConfig.centersSinglePage`). Only the start grows, and never by more
    /// than the whole chapter, margins and spacing included, leaves to spare, so it stays
    /// on one page.
    static func pageInsets(_ config: BrowserLayoutConfig, pageSize: CGSize, root: BlockBox) -> PlatformEdgeInsets {
        var result = insets(config.contentInsets, mode: config.writingMode)
        guard config.centersSinglePage, let painted = paintedExtent(root) else { return result }
        let available = pageSize.height - result.top - result.bottom
        let room = available - documentExtent(root)
        guard room > 0 else { return result }
        // An author page break makes a chapter this short more than a page: whether one ends a
        // page is the walk's to say.
        if config.honorsPageBreaks {
            var walk = PageWalker(box: root, pageSize: pageSize, contentInsets: result, honorsPageBreaks: true)
            if walk.layoutNextPage() != nil, walk.layoutNextPage() != nil { return result }
        }
        let shift = min(room, (available - (painted.end - painted.start)) / 2 - painted.start)
        // Under a point the page would not visibly move.
        if shift >= 1 { result.top += shift }
        return result
    }

    /// The block extent of what `root` paints, in the walker's document coordinates:
    /// from the top of its first line box or block image to the bottom of its last. Edge
    /// margins and the reader's spacing after the last paragraph
    /// (`BrowserLayoutConfig.paragraphSpacing`) paint nothing, so they have no say. Boxes
    /// are placed as `PageWalker` places them. Nil when the chapter has neither.
    static func paintedExtent(_ root: BlockBox) -> (start: CGFloat, end: CGFloat)? {
        var start = CGFloat.infinity
        var end = -CGFloat.infinity
        func visit(_ box: BlockBox, contentTop: CGFloat) {
            // A line with nothing on it, such as an empty anonymous block's, paints nothing.
            for line in box.lines where !line.runs.isEmpty && line.height > 0 {
                start = min(start, contentTop + line.top)
                end = max(end, contentTop + line.top + line.height)
            }
            if box.imageAttachment != nil {
                start = min(start, contentTop)
                end = max(end, contentTop + box.contentSize.height)
            }
            for child in box.children {
                visit(child, contentTop: contentTop + child.frame.minY + child.borders.top + child.padding.top)
            }
        }
        visit(root, contentTop: root.margins.top)
        return start < end ? (start, end) : nil
    }

    static func rect(_ logical: CGRect, blockExtent: CGFloat) -> CGRect {
        LogicalGeometry.physicalRect(LogicalRect(
            origin: LogicalPoint(inline: logical.minX, block: logical.minY),
            size: LogicalSize(inline: logical.width, block: logical.height)),
            mode: .verticalRTL, containerBlockExtent: blockExtent)
    }

    static func page(_ page: PageFragments, mode: ReaderWritingMode,
                     documentBlockExtent: CGFloat) -> PageFragments {
        guard mode == .verticalRTL else { return page }
        let extent = page.pageRect.height
        func fragment(_ value: Fragment) -> Fragment {
            switch value {
            case .group(let children): return .group(children.map(fragment))
            case .text(let t) where t.isCombinedUpright:
                return .text(combinedUpright(t, extent: extent, documentBlockExtent: documentBlockExtent))
            case .text(let t):
                // Decorations are measured from the baseline toward the line's
                // under side, which turns with it.
                var turned = TextFragment(sourceRange: t.sourceRange, nodeID: t.nodeID,
                    linkTarget: t.linkTarget, writingMode: mode,
                    rect: PageLocalRect(rawValue: rect(t.rect.rawValue, blockExtent: extent)),
                    documentRect: DocumentRect(rawValue: rect(t.documentRect.rawValue, blockExtent: documentBlockExtent)),
                    baselineY: extent - t.baselineY, font: t.font, color: t.color, ctLine: t.ctLine,
                    sourceMapping: t.sourceMapping, renderedTextOverride: t.renderedTextOverride)
                turned.isListCounter = t.isListCounter
                turned.isAddedContent = t.isAddedContent
                turned.textDecorations = t.textDecorations
                turned.textEmphasis = t.textEmphasis
                return .text(turned)
            case .fill(let f):
                var turned = FillFragment(
                    rect: PageLocalRect(rawValue: rect(f.rect.rawValue, blockExtent: extent)),
                    documentRect: DocumentRect(rawValue: rect(f.documentRect.rawValue, blockExtent: documentBlockExtent)),
                    color: f.color, cornerRadius: f.cornerRadius,
                    borderTop: f.borderLeft, borderBottom: f.borderRight,
                    borderLeft: f.borderBottom, borderRight: f.borderTop,
                    nodeID: f.nodeID, writingMode: mode, fragmentPosition: f.fragmentPosition,
                    isBackgroundPaint: f.isBackgroundPaint, followsTextColor: f.followsTextColor)
                // CSS places a background by physical sides, so the layer turns with
                // nothing: it is placed against the physical rect in the display list.
                turned.backgroundLayer = f.backgroundLayer
                turned.hostDecoration = f.hostDecoration
                turned.backgroundArea = f.backgroundArea.map {
                    PageLocalRect(rawValue: rect($0.rawValue, blockExtent: extent))
                }
                return .fill(turned)
            case .image(let i):
                return .image(ImageFragment(source: i.source, image: i.image, sourceRange: i.sourceRange,
                    nodeID: i.nodeID, linkTarget: i.linkTarget, writingMode: mode,
                    rect: PageLocalRect(rawValue: rect(i.rect.rawValue, blockExtent: extent)),
                    documentRect: DocumentRect(rawValue: rect(i.documentRect.rawValue, blockExtent: documentBlockExtent)),
                    alt: i.alt, isBackgroundPaint: i.isBackgroundPaint))
            }
        }
        return PageFragments(index: page.index,
            pageRect: PageLocalRect(rawValue: CGRect(origin: .zero, size: size(page.pageRect.rawValue.size, mode: mode))),
            fragments: page.fragments.map(fragment))
    }

    /// A 縦中横 cell, from the line's canonical axes to the page: one em square on
    /// the column's centre line, its text kept horizontal and centred in it both ways.
    /// The canonical rect is the line box at the cell's inline position, `baselineY`
    /// the column's centre line.
    private static func combinedUpright(_ t: TextFragment, extent: CGFloat, documentBlockExtent: CGFloat) -> TextFragment {
        let em = t.rect.rawValue.width
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = t.ctLine.map { CGFloat(CTLineGetTypographicBounds($0, &ascent, &descent, nil)) } ?? em
        func cell(_ line: CGRect, centre: CGFloat, blockExtent: CGFloat) -> CGRect {
            let square = rect(CGRect(x: line.minX, y: centre - em / 2, width: em, height: em), blockExtent: blockExtent)
            return CGRect(x: square.midX - width / 2, y: square.minY, width: width, height: square.height)
        }
        let page = cell(t.rect.rawValue, centre: t.baselineY, blockExtent: extent)
        let documentCentre = t.documentRect.rawValue.minY + (t.baselineY - t.rect.rawValue.minY)
        let document = cell(t.documentRect.rawValue, centre: documentCentre, blockExtent: documentBlockExtent)
        var fragment = TextFragment(sourceRange: t.sourceRange, nodeID: t.nodeID, linkTarget: t.linkTarget,
            writingMode: .horizontal, rect: PageLocalRect(rawValue: page),
            documentRect: DocumentRect(rawValue: document),
            baselineY: page.minY + (em + ascent - descent) / 2, font: t.font, color: t.color, ctLine: t.ctLine,
            sourceMapping: t.sourceMapping, renderedTextOverride: t.renderedTextOverride)
        // Across the page the line's extent, as every other character of the column takes;
        // down it the cell's.
        let line = t.rect.rawValue
        fragment.combinedUpright = CombinedUprightColumn(
            rect: rect(CGRect(x: line.minX, y: line.minY, width: em, height: line.height), blockExtent: extent))
        fragment.isListCounter = t.isListCounter
        fragment.isAddedContent = t.isAddedContent
        fragment.textEmphasis = t.textEmphasis
        return fragment
    }
}

/// Vertical scope: text, ruby, authored 縦中横, images inline or as blocks (upright, an
/// inline one centred on the column's central baseline: WKWebView, the app's fixture
/// S005a), floats, inline-blocks, and sizes both ways, percentages, viewport units and
/// sums included.
///
/// Layout runs on the canonical axes (`LogicalFlow.style`), so a float, an inline-block
/// and a size limit are the ones horizontal text has, turned: `float: left` is the top of
/// the column, `max-height` the longest a column may be, `min-width` the least room a
/// block takes across the page, `max-width` the most, the text running on past it.
/// Measured against WKWebView on the app's fixtures S020 and S034. Across the page is the
/// block axis: a percentage of it, alone or in `calc()`, resolves against a block of a
/// definite width and leaves the property auto otherwise, as WKWebView (iOS 27.2) does
/// for `img { max-width: 100% }` in a paragraph; a block's percentage width stays auto
/// even then, as a percentage height does in horizontal text.
///
/// Media are pictures by the time layout meets them (`BrowserLayoutSemanticContent.prepareMedia`):
/// a video or an audio bar stands at its own width and height, centred on the column, as
/// WKWebView sets it (iOS 27.2).
///
/// A table lays out on the transposed axes as a horizontal one does: its rows run from
/// right to left and each row's cells from top to bottom, as WKWebView (iOS 27.2) sets them.
///
/// So do a flex container and a box positioned in one (`FlexSupport`, `PositionSupport`):
/// a flex row runs down the column and a column from right to left, and a box is pinned by
/// its `right` and its `top` or `bottom`.
///
/// A gaiji picture or a 縦中横 cell in a ruby's base or reading is set on that line
/// (`HorizontalRubySupport`). Another picture in a ruby and vector SVG are still turned away.
/// Consumers receive a fact, never an empty page.
enum VerticalTextSupport {
    /// `mediaPrepared`: the tree layout meets, after the media pass, which has made every
    /// embedding element it can a picture; without it, the tree as written, which admission
    /// judges as layout will meet it.
    static func accepts(_ node: ComputedStyleNode, inRuby: Bool = false,
                        mediaPrepared: Bool = false) -> Bool {
        // An img is `inline-block` by the UA sheet, and laid out as a replaced element
        // whatever its display; only another element's inline-block is a block container.
        // An svg that only wraps one picture (the usual cover page) is that
        // picture: a replaced element, like an img.
        let image = node.tag == "img"
            || node.semanticElement.map { BoxTreeBuilder.svgWrappedImageSource($0) != nil || $0.svgRenderability == .empty } == true
        let displayed = !node.style.isHidden && node.style.display != .none
        // Before the pass, an embedding element that will be a picture is one already: a
        // video with nothing to play is an empty box (`prepareMedia`).
        let embedded = !mediaPrepared && displayed && (["video", "audio", "iframe", "embed", "canvas"].contains(node.tag)
            || (node.tag == "object" && EmbeddedContent.objectIsPicture(node)))
        // A gaiji in a ruby's base or reading is set upright on that line as any inline
        // picture is (`HorizontalRubySupport.isBasePicture`).
        let rubyPicture = inRuby && HorizontalRubySupport.isBasePicture(node)
        if (node.tag == "svg" && !image) || ((image || embedded) && inRuby && !rubyPicture) {
            return false
        }
        let ruby = inRuby || ["ruby", "rb", "rt", "rtc", "rp"].contains(node.tag)
        switch node.style.textCombineUpright {
        // The cascade ignores a value it does not know (`ComputedStylePropertyApplier`).
        case .none, .unsupported: break
        // A combined run is one upright cell of plain text, in a ruby's base or reading a cell
        // of that line. A ruby element that combines hands the value to base and reading at
        // once, which nothing has measured.
        case .all, .digits: if node.tag == "ruby" { return false }
        }
        return node.children.allSatisfy {
            if case .element(let child) = $0 {
                return accepts(child, inRuby: ruby, mediaPrepared: mediaPrepared)
            }
            return true
        }
    }
}

extension CSSLength {
    /// The length on the transposed axes: a viewport unit of one axis is one of the other.
    var turned: CSSLength {
        switch self {
        case .vh(let value): return .vw(value)
        case .vw(let value): return .vh(value)
        case .calc(var sum):
            swap(&sum.vh, &sum.vw)
            return .calc(sum)
        default: return self
        }
    }
}

/// The column a 縦中横 cell stands in, on the page: across it the extent of the cell's line, the
/// column's width as every other character of it takes; down it the cell's. A range in the
/// cell is selected, highlighted and underlined over it (`BrowserTextGeometry`): the cell's
/// text is horizontal and only as wide as its glyphs, centred in the column. A class, so a text
/// fragment that carries it grows by one pointer.
final class CombinedUprightColumn: Sendable {
    let rect: CGRect

    init(rect: CGRect) {
        self.rect = rect
    }

    /// A cell the walker emitted, before `LogicalFlow.page` places it.
    static let unplaced = CombinedUprightColumn(rect: .null)
}
