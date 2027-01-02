import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Accumulates the chapter's collapsed source text. Runs' `sourceRange`s point
/// into `text`; concatenating them in document order reassembles the text.
struct SourceTextBuilder {
    private(set) var text = ""
    // Re-bridging the growing chapter for every inline run makes content
    // preparation quadratic. UTF-16 offsets are additive, including surrogate pairs.
    private(set) var currentOffset = 0
    /// Where each picture's U+FFFC sits, ascending.
    private(set) var pictureOffsets: [Int] = []

    @discardableResult
    mutating func append(_ s: String) -> NSRange {
        let range = NSRange(location: currentOffset, length: (s as NSString).length)
        text.append(s)
        currentOffset += range.length
        return range
    }

    /// A picture's one character of source text. Every picture element takes it, drawn or
    /// not: whether an image loads must never move the offsets after it.
    mutating func appendPicture() -> NSRange {
        pictureOffsets.append(currentOffset)
        return append("\u{FFFC}")
    }

    /// Where a picture the client added to the chapter sits (`BrowserAddedContent`): before the
    /// next character of the source, owning none of it. The source text, every offset in it
    /// and `pictureOffsets` are what they are without the picture.
    func addedPictureRange() -> NSRange {
        NSRange(location: currentOffset, length: 0)
    }

    /// A picture's place in the source: a character of its own, or none for one the client added.
    mutating func pictureRange(for node: ComputedStyleNode) -> NSRange {
        BrowserAddedContent.marks(node) ? addedPictureRange() : appendPicture()
    }
}

/// ComputedStyleNode tree → block box tree, preserving DOM order.
///
/// A block's children are either block boxes or inline content. Inline content
/// is gathered into runs; whenever a block sibling interrupts the inline flow,
/// the pending runs are flushed into a NEW anonymous block AT THAT POSITION —
/// interleaving order (inline/block/inline) is fully preserved, and content is
/// never merged across a block sibling.
///
/// This stage also builds the chapter `sourceText` (one collapse pass, shared
/// with line layout) and resolves replaced elements (`<img>`).
enum BoxTreeBuilder {

    static func buildBlock(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        shrinkingPieces: inout [BlockBox],
        containerWidth: CGFloat? = nil,
        imageLoader: (String) -> PlatformImage?
    ) -> BlockBox {
        var boxCount = 0
        let box = buildBlockInternal(
            for: node, config: config, containerWidth: containerWidth ?? config.renderWidth,
            sourceText: &sourceText, anchors: &anchors,
            imageLoader: imageLoader, boxCount: &boxCount
        )
        Self.linkParents(box)
        // Before the reader's text styling, which shapes each run in the style the run has;
        // a piece that shrinks to fit is measured after it, as it is shaped, once the
        // client's text is laid out with it (`supplementing`).
        shrinkingPieces = ParagraphSegmentation.apply(to: box, sourceText: sourceText.text, config: config)
        BrowserReaderTextStyling.prepare(root: box, sourceText: sourceText.text, config: config)
        #if DEBUG
        assertUnformatted(box)
        #endif
        return box
    }

    /// Lays out the client's text with the units of `box`'s text (`TextSupplements`), after
    /// whatever reads the chapter's own text from the boxes, and measures the pieces that
    /// shrink to fit. Returns the units the client was offered.
    static func supplementing(_ box: BlockBox, shrinkingPieces: [BlockBox], sourceText: String,
                              config: BrowserLayoutConfig) -> [BrowserTextUnit] {
        // Without a supplier there is nothing to offer, and the boxes stay as built. Collecting
        // the units cost 0.89% of layout on 723 chapters of 17 books (53,117 units; 2026-12-19).
        guard config.textSupplements != nil else {
            ParagraphSegmentation.measure(shrinkingPieces, config: config)
            return []
        }
        let (units, cut) = TextSupplements.collect(box)
        let offered = TextSupplements.publicUnits(units, sourceText: sourceText)
        let shrinking = TextSupplements.apply(units, offered: offered, cut: cut, shrinking: shrinkingPieces,
                                              sourceText: sourceText, config: config)
        ParagraphSegmentation.measure(shrinking, config: config)
        return offered
    }

    /// DEBUG-only: links each box to its parent for ancestry diagnostics.
    static func linkParents(_ box: BlockBox) {
        for child in box.children + box.inlineBlockBoxes {
            child.parentBox = box
            linkParents(child)
        }
    }

    private static func buildBlockInternal(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        boxCount += 1
        let contentStart = sourceText.currentOffset
        var kids: [BlockBox] = []
        var pendingInline: [InlineRun] = []
        var assignedFirstInlineContext = false
        // anchor IDs that will register at the first text run appended under them
        var anchorStack: [String] = []
        if let anchor = node.anchorID { anchorStack.append(anchor) }
        appendInsideMarker(of: node, to: &pendingInline, at: sourceText.currentOffset)

        for child in node.children {
            switch child {
            case .text(let raw):
                appendText(raw, of: node, config: config, to: &pendingInline, sourceText: &sourceText,
                           anchors: &anchors, anchorStack: &anchorStack)
            case .element(let elementNode):
                if elementNode.tag == "br" {
                    appendLineBreak(elementNode, to: &pendingInline, sourceText: &sourceText)
                } else if let element = elementNode.semanticElement,
                          let svgSource = Self.svgWrappedImageSource(element) {
                    registerAnchors(&anchorStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    appendSVGImageRun(elementNode, source: svgSource, to: &pendingInline,
                                      sourceText: &sourceText, imageLoader: imageLoader)
                } else if let element = elementNode.semanticElement, element.svgRenderability == .empty {
                    registerAnchors(&anchorStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    appendEmptySVGRun(elementNode, element: element, to: &pendingInline, sourceText: &sourceText)
                } else if elementNode.tag == "img" {
                    registerAnchors(&anchorStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    if isBlockImage(elementNode) {
                        flushGroup(
                            &pendingInline,
                            of: node,
                            into: &kids,
                            assignedFirstInlineContext: &assignedFirstInlineContext
                        )
                        kids.append(makeBlockImageBox(for: elementNode, sourceText: &sourceText,
                                                      imageLoader: imageLoader))
                    } else {
                        appendImageRun(elementNode, to: &pendingInline, sourceText: &sourceText,
                                       imageLoader: imageLoader)
                    }
                } else if elementNode.tag == "ruby", setsAsRuby(elementNode) {
                    appendRubyRun(
                        elementNode,
                        to: &pendingInline,
                        sourceText: &sourceText,
                        anchors: &anchors,
                        anchorStack: &anchorStack,
                        combinesUpright: config.writingMode == .verticalRTL,
                        imageLoader: imageLoader
                    )
                } else if isReadingOfLaidOutRuby(elementNode, in: node) {
                    appendReadingOfLaidOutRuby(elementNode, to: &pendingInline, at: sourceText.currentOffset)
                } else if formsOwnBox(elementNode) {
                    flushGroup(
                        &pendingInline,
                        of: node,
                        into: &kids,
                        assignedFirstInlineContext: &assignedFirstInlineContext
                    )
                    registerAnchors(&anchorStack, anchors: &anchors, at: sourceText.currentOffset)
                    kids.append(buildOwnBox(
                        for: elementNode, config: config,
                        containerWidth: containerWidth,
                        sourceText: &sourceText, anchors: &anchors,
                        imageLoader: imageLoader, boxCount: &boxCount
                    ))
                } else if formsAtomicInline(elementNode) {
                    appendInlineBlockRun(
                        elementNode, to: &pendingInline, config: config,
                        containerWidth: containerWidth,
                        sourceText: &sourceText, anchors: &anchors, anchorStack: &anchorStack,
                        imageLoader: imageLoader, boxCount: &boxCount
                    )
                } else if isUndisplayed(elementNode) {
                    continue
                } else {
                    // A block inside inline content splits it (CSS 2.1 §9.2.1.1):
                    // the inline content so far closes into an anonymous block and
                    // the block joins this container's children, in document order.
                    collectInline(
                        elementNode, into: &pendingInline, config: config,
                        containerWidth: containerWidth,
                        sourceText: &sourceText, anchors: &anchors,
                        anchorStack: &anchorStack, imageLoader: imageLoader,
                        boxCount: &boxCount
                    ) { block, runs, sourceText, anchors, pendingAnchors, boxCount in
                        flushGroup(
                            &runs,
                            of: node,
                            into: &kids,
                            assignedFirstInlineContext: &assignedFirstInlineContext
                        )
                        registerAnchors(&pendingAnchors, anchors: &anchors, at: sourceText.currentOffset)
                        kids.append(buildOwnBox(
                            for: block, config: config,
                            containerWidth: containerWidth,
                            sourceText: &sourceText, anchors: &anchors,
                            imageLoader: imageLoader, boxCount: &boxCount
                        ))
                    }
                }
            }
        }
        // A container with in-flow block children holds block boxes only (CSS
        // 2.1 §9.2.1.1). Inline content after the last block closes into an
        // anonymous block too; left on the container, its lines started at the
        // container's top and were painted over the first block. Floats are
        // out of flow and do not count: text after a drop cap stays the
        // container's own and wraps around it.
        if kids.contains(where: { !$0.isOutOfFlow }) {
            flushGroup(
                &pendingInline,
                of: node,
                into: &kids,
                assignedFirstInlineContext: &assignedFirstInlineContext
            )
        }
        // An id with no content after it in this block — an empty `<div id>`, a trailing
        // `<a id></a>` — resolves to where the block ends, where the next content starts.
        registerAnchors(&anchorStack, anchors: &anchors, at: sourceText.currentOffset)
        return finishBlock(for: node, kids: kids, pendingInline: pendingInline,
                           assignedFirstInlineContext: assignedFirstInlineContext,
                           contentStart: contentStart, containerWidth: containerWidth, config: config)
    }

    // The helpers below keep whole styles off `buildBlockInternal`'s frame. A `ComputedStyle`
    // is over a kilobyte, an unoptimized build gives every read of `node.style` its own copy
    // on the stack, and that function recurses once per level of nesting on threads with a
    // 512 KB stack: with these reads inline it took 57 KB a level and seven nested `<div>`s
    // overflowed.

    /// The box for `node`, once its children are built.
    private static func finishBlock(
        for node: ComputedStyleNode, kids: [BlockBox], pendingInline: [InlineRun],
        assignedFirstInlineContext: Bool, contentStart: Int, containerWidth: CGFloat,
        config: BrowserLayoutConfig
    ) -> BlockBox {
        var assignedFirstInlineContext = assignedFirstInlineContext
        var boxStyle = node.style
        if node.tag == "::first-letter", boxStyle.isFloated, boxStyle.width == .auto {
            let attributed = NSMutableAttributedString()
            for run in pendingInline {
                attributed.append(InlineLayout.measuredText(of: run, rootFontSize: config.rootFontSize,
                    percentBase: containerWidth, resolver: config.fontResolver))
            }
            let line = CTLineCreateWithAttributedString(attributed)
            boxStyle.width = .px(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        } else if (boxStyle.isFloated && config.writingMode == .horizontal) || (boxStyle.isAbsolutelyPositioned
                                         && (boxStyle.insetLeft == nil || boxStyle.insetRight == nil)),
                  boxStyle.width == .auto {
            // CSS §10.3.5 shrink-to-fit: the float needs a definite used width
            // before layout, measured from its own content. So does a box
            // positioned by one side (§10.3.7), in vertical text on the
            // canonical axes: across the column it is as long as its text
            // (measured, WKWebView iOS 27.2, the app's S038).
            var available = containerWidth - horizontalExtras(of: boxStyle, percentBase: containerWidth, config: config)
            if boxStyle.isAbsolutelyPositioned {
                // The side it is pinned by takes that much of the containing block (§10.3.7).
                for inset in [boxStyle.insetLeft, boxStyle.insetRight].compactMap({ $0 }) {
                    available -= config.resolve(inset, emBase: boxStyle.fontSize, percentBase: containerWidth) ?? 0
                }
            }
            available = max(0, available)
            boxStyle.width = .px(shrinkToFitWidth(
                kids: kids, trailingInline: visibleRuns(pendingInline),
                available: available, config: config, flexRow: flexRowGap(of: boxStyle, config: config)
            ))
        }
        let box = BlockBox(style: boxStyle, boxType: .block, children: kids)
        Self.attachDebugIdentity(box, node: node)
        if boxStyle.isFlexContainer {
            // Its in-flow children are its items, measured here, where the fonts are.
            for kid in kids where !kid.isAbsolutelyPositioned {
                kid.flexItem = FlexItemState(
                    authored: kid.style,
                    maxContentWidth: maxContentWidth(of: kid, available: containerWidth, config: config))
            }
        }
        let trailingVisibleRuns = visibleRuns(pendingInline)
        if !trailingVisibleRuns.isEmpty {
            box.inlineRuns = trailingVisibleRuns
            box.ownsFirstFormattedLine = !assignedFirstInlineContext
            assignedFirstInlineContext = true
        }
        _ = assignedFirstInlineContext
        // The item's content is complete, so its first line can be found now.
        if let marker = ListMarker.make(for: box, ordinal: node.listItemOrdinal, nodeID: node.nodeID,
                                        sourceLocation: contentStart, config: config) {
            ListMarker.anchor(marker, in: box)
        }
        return box
    }

    private static func flushGroup(
        _ runs: inout [InlineRun], of node: ComputedStyleNode, into kids: inout [BlockBox],
        assignedFirstInlineContext: inout Bool
    ) {
        flushGroup(&runs, style: node.style, into: &kids, assignedFirstInlineContext: &assignedFirstInlineContext)
    }

    private static func appendLineBreak(_ node: ComputedStyleNode, to runs: inout [InlineRun],
                                        sourceText: inout SourceTextBuilder) {
        // Forced line break: survives every whitespace mode.
        let range = sourceText.append("\n")
        runs.append(InlineRun(
            text: "\n", style: node.style,
            sourceRange: range, nodeID: node.nodeID,
            linkTarget: node.linkTarget, isHardBreak: true
        ))
    }

    private static func makeBlockImageBox(for node: ComputedStyleNode, sourceText: inout SourceTextBuilder,
                                          imageLoader: (String) -> PlatformImage?) -> BlockBox {
        let attachment = makeBlockImage(for: node, imageLoader: imageLoader)
        let box = BlockBox(style: node.style, boxType: .block)
        box.imageAttachment = attachment
        box.imageSourceRange = sourceText.pictureRange(for: node)
        Self.attachDebugIdentity(box, node: node)
        return box
    }

    private static func isBlockImage(_ node: ComputedStyleNode) -> Bool {
        node.style.isFloated || node.style.display == .block
    }
    private static func formsOwnBox(_ node: ComputedStyleNode) -> Bool { formsOwnBox(node.style) }
    private static func formsAtomicInline(_ node: ComputedStyleNode) -> Bool { formsAtomicInline(node.style) }
    private static func isUndisplayed(_ node: ComputedStyleNode) -> Bool { node.style.display == .none }
    private static func isTable(_ node: ComputedStyleNode) -> Bool {
        node.style.display == .table || TableSupport.laysOutAsInlineTable(node)
    }

    private static func appendText(
        _ raw: String, of node: ComputedStyleNode, config: BrowserLayoutConfig, to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder, anchors: inout [String: Int], anchorStack: inout [String]
    ) {
        appendTextNode(
            raw, style: node.style, nodeID: node.nodeID, link: node.linkTarget,
            combinesUpright: config.writingMode == .verticalRTL,
            to: &runs, sourceText: &sourceText,
            anchors: &anchors, anchorStack: &anchorStack
        )
    }

    /// The containing-block inline size for THIS node's children: the node's
    /// resolved width when non-auto, else the parent width. Percent widths
    /// resolve against the parent width (CSS 2.1 §10.3).
    private static func childContainerWidth(
        of node: ComputedStyleNode,
        parentWidth: CGFloat,
        config: BrowserLayoutConfig
    ) -> CGFloat {
        let resolved = config.resolve(node.style.width, emBase: node.style.fontSize, percentBase: parentWidth)
        guard case .auto = node.style.width, resolved == nil else {
            return min(max(resolved ?? parentWidth, 0), parentWidth)
        }
        return parentWidth
    }

    /// Children laid out as boxes of their own, never as inline content: block
    /// containers, tables and floats.
    private static func formsOwnBox(_ style: ComputedStyle) -> Bool {
        style.display == .table || style.isFloated || style.display == .block
    }

    /// Block-level boxes met inside inline content. They split it (CSS 2.1
    /// §9.2.1.1) and are built by `buildOwnBox` like a direct child. A float
    /// whose display is still inline is not one: floats are out of flow and
    /// never split an inline box, and the engine has no float anchored inside
    /// a line, so such a float stays inline text as it always has.
    private static func splitsInlineBox(_ style: ComputedStyle) -> Bool {
        style.display == .table || style.display == .block
    }

    /// An inline-block: a block container of its own, placed on the line as one
    /// atomic box (CSS 2.1 §9.2.2). img/svg/canvas carry the same display from
    /// the UA sheet but are replaced elements, handled before this is asked;
    /// a floated inline-block is a float. Horizontal only: admission sends
    /// vertical chapters holding one to the legacy engine.
    private static func formsAtomicInline(_ style: ComputedStyle) -> Bool {
        style.display == .inlineBlock && !style.isFloated
    }

    private static func buildOwnBox(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        if isTable(node) {
            return buildTable(
                for: node, config: config,
                containerWidth: containerWidth,
                sourceText: &sourceText, anchors: &anchors,
                imageLoader: imageLoader, boxCount: &boxCount
            )
        }
        let childContainer = Self.childContainerWidth(
            of: node, parentWidth: containerWidth, config: config
        )
        return buildBlockInternal(
            for: node, config: config,
            containerWidth: childContainer,
            sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader,
            boxCount: &boxCount
        )
    }

    // MARK: - Shrink-to-fit (CSS 2.1 §10.3.5)

    /// Preferred (max-content) width of a width:auto float, clamped to the
    /// available width. The preferred-minimum side of the formula only
    /// diverges for unbreakable content wider than the page; clamping there is
    /// the non-overflowing reading, so it is not measured separately.
    private static func shrinkToFitWidth(
        kids: [BlockBox],
        trailingInline: [InlineRun],
        available: CGFloat,
        config: BrowserLayoutConfig,
        flexRow: CGFloat? = nil
    ) -> CGFloat {
        let own = maxInlineWidth(trailingInline, available: available, config: config)
        let inner = max(own, childrenMaxContentWidth(kids, available: available, config: config, flexRow: flexRow))
        return min(max(inner, 0), available)
    }

    /// The gap between the items of a flex container that sets them in a row;
    /// nil for any other box. Such a row is as wide as its items together.
    private static func flexRowGap(of style: ComputedStyle, config: BrowserLayoutConfig) -> CGFloat? {
        guard style.isFlexContainer, !style.flexIsColumn else { return nil }
        return style.flex.columnGap.flatMap {
            config.resolve($0, emBase: style.fontSize, percentBase: 0)
        } ?? 0
    }

    /// What a box's children make of its max-content width: the widest of
    /// them, or all of them and the gaps between when they are a flex row.
    private static func childrenMaxContentWidth(
        _ kids: [BlockBox], available: CGFloat, config: BrowserLayoutConfig, flexRow: CGFloat?
    ) -> CGFloat {
        let widths = kids.filter { !$0.isAbsolutelyPositioned }
            .map { preferredOuterWidth(of: $0, available: available, config: config) }
        guard let gap = flexRow else { return widths.max() ?? 0 }
        return widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1))
    }

    /// A block picture's natural size along the line, before layout sizes it: in
    /// vertical text its height runs across the column (`LogicalFlow.size`).
    private static func naturalInlineSize(of attachment: AtomicInline, config: BrowserLayoutConfig) -> CGFloat {
        LogicalFlow.size(attachment.image.size, mode: config.writingMode).width
    }

    /// A child box's margin-box contribution to its parent's preferred width.
    private static func preferredOuterWidth(of box: BlockBox, available: CGFloat, config: BrowserLayoutConfig) -> CGFloat {
        let style = box.style
        let extras = horizontalExtras(of: style, percentBase: available, config: config)
        if let attachment = box.imageAttachment {
            return naturalInlineSize(of: attachment, config: config) + extras
        }
        if let explicit = config.resolve(style.width, emBase: style.fontSize, percentBase: available) {
            return max(explicit, 0) + extras
        }
        return maxContentWidth(of: box, available: available, config: config) + extras
    }

    /// A table box's preferred content width: its columns' (`TableLayout.
    /// preferredWidth`) and the spacing around them. Nil for any other box and
    /// for a table of no columns.
    private static func tablePreferredContentWidth(of box: BlockBox, config: BrowserLayoutConfig) -> CGFloat? {
        guard box.styleIsTable, let columns = box.tableColumnMaxContent, !columns.isEmpty else { return nil }
        let spacing = TableLayout.borderSpacing(
            of: box.style, rootFontSize: config.rootFontSize,
            viewportWidth: config.layoutViewport?.width, viewportHeight: config.layoutViewport?.height).horizontal
        return spacing * CGFloat(columns.count + 1) + TableLayout.preferredWidth(bases: columns, kinds: box.tableColumnKinds)
    }

    /// A box's max-content width, content box only: its widest unwrapped line
    /// or its widest child's margin box.
    static func maxContentWidth(of box: BlockBox, available: CGFloat, config: BrowserLayoutConfig) -> CGFloat {
        // A table's is its columns', not its widest cell's.
        if let preferred = tablePreferredContentWidth(of: box, config: config) { return preferred }
        let style = box.style
        var indent: CGFloat = 0
        if box.ownsFirstFormattedLine, case .length(let length) = style.textIndent {
            indent = config.resolve(length, emBase: style.fontSize, percentBase: available) ?? 0
        }
        let own = maxInlineWidth(box.inlineRuns, indent: indent, available: available, config: config)
        let kids = childrenMaxContentWidth(box.children, available: available, config: config,
                                           flexRow: flexRowGap(of: style, config: config))
        return max(own, kids)
    }

    /// The widest single line the runs form without wrapping: hard breaks end
    /// a line, and the first formatted line carries the box's text-indent.
    private static func maxInlineWidth(
        _ runs: [InlineRun], indent: CGFloat = 0, available: CGFloat, config: BrowserLayoutConfig
    ) -> CGFloat {
        var maxWidth: CGFloat = 0
        var segment = NSMutableAttributedString()
        // Inline-blocks on the line being measured: they share it with the text.
        var segmentBoxes: CGFloat = 0
        var isFirstSegment = true
        func flushSegment() {
            guard segment.length > 0 || segmentBoxes > 0 else { return }
            // Measured as it will be shaped: CJK text in its language's font, whose
            // advances differ from the font the run asked for (`InlineLayout`).
            // Two Han characters measured in the system font came out 0.3px
            // narrower than they were set, and a box made that wide broke them
            // over two lines.
            if let style = config.cjkTypographyStyle {
                CJKTypography.apply(to: segment, style: style, vertical: false)
            }
            // Down a column the line is set without the font's pair kerning, and upright
            // runs take their vertical advances.
            if config.writingMode == .verticalRTL {
                InlineLayout.disableFontKerning(in: segment)
                InlineLayout.standUprightRuns(in: segment)
            }
            let line = CTLineCreateWithAttributedString(segment)
            var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + segmentBoxes
            if isFirstSegment { width += indent }
            isFirstSegment = false
            maxWidth = max(maxWidth, width)
            segment = NSMutableAttributedString()
            segmentBoxes = 0
        }
        for run in runs {
            if run.isHardBreak {
                flushSegment()
                continue
            }
            if let atomic = run.atomic {
                // A picture sits on the line with what is either side of it: a line that
                // does not wrap is not broken around it. Measured apart, `aa<img/>bb` in a
                // float was as wide as its widest piece, and a box's margin around the
                // picture was left out.
                segment.append(InlineLayout.placeholder(width: preferredWidth(of: atomic, style: run.style,
                                                                              config: config)))
                continue
            }
            if let unit = run.inlineBlock {
                segmentBoxes += preferredOuterWidth(of: unit, available: available, config: config)
                continue
            }
            if var unit = run.ruby {
                // The room the line gives it: its base or its annotation, whichever is longer.
                // On the line it is a box between the text either side, which is not kerned
                // across it. A gaiji in its base or a reading takes the width its style gives it.
                func preferred(_ atomic: AtomicInline, _ style: ComputedStyle) -> AtomicInline {
                    AtomicInline(
                        source: atomic.source, image: atomic.image,
                        usedSize: CGSize(width: preferredWidth(of: atomic, style: style, config: config),
                                         height: atomic.usedSize.height),
                        nodeID: atomic.nodeID, linkTarget: atomic.linkTarget, descent: atomic.descent)
                }
                for index in unit.base.indices {
                    if let atomic = unit.base[index].atomic {
                        unit.base[index].atomic = preferred(atomic, unit.base[index].style)
                    }
                }
                func prefer(_ annotation: inout RubyAnnotation) {
                    for index in annotation.pieces.indices {
                        if let atomic = annotation.pieces[index].atomic {
                            annotation.pieces[index].atomic = preferred(atomic, annotation.pieces[index].style)
                        }
                    }
                }
                prefer(&unit.annotation)
                for index in unit.inner.indices { prefer(&unit.inner[index].annotation) }
                // In the reader's text styling, as the line shapes it (`InlineLayout`).
                segment.append(InlineLayout.placeholder(width: RubyInlineLayout.measure(
                    unit: unit, fontResolver: config.fontResolver, attributedSource: run.attributedSource,
                    writingMode: config.writingMode, cjkTypographyStyle: config.cjkTypographyStyle).advance))
                continue
            }
            segment.append(InlineLayout.measuredText(of: run, rootFontSize: config.rootFontSize,
                percentBase: available, resolver: config.fontResolver))
        }
        flushSegment()
        return maxWidth
    }

    /// A picture's width on a line measured before its container's width is known: the
    /// size layout will give it from its own lengths, viewport units among them, on the
    /// axes layout runs on (its picture turned with them in vertical text). A percentage
    /// of the container counts as auto here, a limit in one as none (CSS Sizing 3 §5.2.1,
    /// cyclic percentages). Its intrinsic size alone made a box in vertical text as long
    /// as the picture was wide.
    private static func preferredWidth(of atomic: AtomicInline, style: ComputedStyle,
                                       config: BrowserLayoutConfig) -> CGFloat {
        var own = style
        if own.width.containsPercentage { own.width = .auto }
        if own.maxWidth?.containsPercentage == true { own.maxWidth = nil }
        if own.minWidth?.containsPercentage == true { own.minWidth = nil }
        return BlockLayout.resolveReplacedSize(
            intrinsic: LogicalFlow.size(atomic.image.size, mode: config.writingMode),
            style: own, containerWidth: 0, rootFontSize: config.rootFontSize,
            viewportHeight: config.layoutViewport?.height, viewportWidth: config.layoutViewport?.width,
            textWritingMode: config.writingMode).width
    }

    private static func horizontalExtras(of style: ComputedStyle, percentBase: CGFloat, config: BrowserLayoutConfig) -> CGFloat {
        func resolve(_ length: CSSLength?) -> CGFloat {
            length.flatMap {
                config.resolve($0, emBase: style.fontSize, percentBase: percentBase)
            } ?? 0
        }
        return resolve(style.paddingLeft) + resolve(style.paddingRight)
            + style.borderLeftWidth + style.borderRightWidth
            + resolve(style.marginLeft) + resolve(style.marginRight)
    }

    // MARK: - Tables

    /// Builds a table box. Row groups and rows are pure structure; cells are
    /// ordinary block containers. Bare rows stay direct children (TableLayout
    /// accepts them, so the CSS anonymous-row-group fixup buys nothing), and
    /// groups are reordered per CSS 2.1 §17.2.1: header groups first, footer
    /// groups last. Admission guarantees only supported structure reaches here.
    ///
    /// A `width: auto` table shrink-to-fits the columns' max-content widths.
    /// The value is pinned here — where the font resolver is available — so the
    /// ordinary block path sees a definite used width and can center the table
    /// through its auto margins. The per-column bases ride on the box for
    /// TableLayout's final distribution.
    private static func buildTable(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        var anchorStack: [String] = []
        registerAnchors(&anchorStack, ownID: node.anchorID, anchors: &anchors, at: sourceText.currentOffset)

        // The parts are built in the order they are drawn, top captions, header
        // groups, body groups and bare rows, footer groups, bottom captions, so
        // that the text runs down the table as the pages do: a footer group or a
        // bottom caption written first had its text on the table's last page
        // ahead of every page before it, and that page's start found the first.
        var topCaptions: [ComputedStyleNode] = [], bottomCaptions: [ComputedStyleNode] = []
        var headerNodes: [ComputedStyleNode] = [], bodyNodes: [ComputedStyleNode] = []
        var footerNodes: [ComputedStyleNode] = []
        var columnStyles = TableColumnStyles()
        for child in node.children {
            guard case .element(let element) = child else { continue }
            switch element.style.display {
            case .tableCaption:
                if element.style.captionSideBottom { bottomCaptions.append(element) } else { topCaptions.append(element) }
            case .tableColumnGroup:
                appendTableColumns(ofGroup: element, to: &columnStyles)
            case .tableColumn:
                columnStyles.append(TableColumnStyle(column: element.style, group: nil), columns: columnSpan(of: element))
            case .tableHeaderGroup: headerNodes.append(element)
            case .tableFooterGroup: footerNodes.append(element)
            case .tableRowGroup, .tableRow: bodyNodes.append(element)
            default: continue
            }
        }
        func caption(_ element: ComputedStyleNode, bottom: Bool) -> (box: BlockBox, bottom: Bool) {
            (buildTableCaption(
                for: element, config: config, containerWidth: containerWidth,
                sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount
            ), bottom)
        }
        func group(_ element: ComputedStyleNode) -> BlockBox {
            element.style.display == .tableRow
                ? buildTableRow(
                    for: element, config: config, containerWidth: containerWidth,
                    sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount)
                : buildTableRowGroup(
                    for: element, config: config, containerWidth: containerWidth,
                    sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount)
        }
        var captions = topCaptions.map { caption($0, bottom: false) }
        let groups = (headerNodes + bodyNodes + footerNodes).map(group)
        captions += bottomCaptions.map { caption($0, bottom: true) }
        let columnCount = assignTableGrid(groups: groups)

        // The collapsing border model decides every grid edge before anything is
        // measured: a cell's half of each edge is part of its width.
        var tableStyle = node.style
        var collapsed: CollapsedTableBorders.Painted?
        if node.style.borderCollapse == .collapse {
            tableStyle = CollapsedTableBorders.resolve(table: node.style, groups: groups, columnCount: columnCount)
            // The table paints none of them: its cells paint the grid.
            collapsed = CollapsedTableBorders.Painted()
        }

        let extras = horizontalExtras(of: tableStyle, percentBase: containerWidth, config: config)
        let available = max(0, containerWidth - extras)
        let measured = measureTableColumns(groups: groups, columnCount: columnCount,
                                           columnStyles: columnStyles, available: available, config: config)
        let columns = measured.widths

        let box = BlockBox(style: tableStyle, boxType: .block, children: groups)
        // An inline-table is a table inside; its run on the line keeps the inline display.
        box.style.display = .table
        box.tableColumnMaxContent = columns
        box.tableColumnKinds = measured.kinds
        if case .auto = tableStyle.width {
            // An auto width is the columns' preferred width, at most what the
            // containing block leaves where the table is laid out (BlockLayout's
            // shrink-to-fit): a table in a cell fits the cell's width.
            box.shrinkToFitContentWidth = tablePreferredContentWidth(of: box, config: config)
        }
        box.tableColumnStyles = columnStyles
        box.collapsedBorders = collapsed
        Self.attachDebugIdentity(box, node: node)
        guard !captions.isEmpty else { return box }
        return tableWrapper(around: box, captions: captions, containerWidth: containerWidth, config: config)
    }

    /// A table with captions is a wrapper box holding the captions and the
    /// table box (CSS 2.1 §17.4): the wrapper takes the table's margins, the
    /// table box keeps its borders, padding and background, and the captions
    /// are as wide as the table box, above it or below it by `caption-side`.
    /// The table box's width and the wrapper's are decided together
    /// (`TableWrapperSizing`), so that a percentage keeps meaning the table's
    /// containing block and the wrapper is exactly as wide; here against the
    /// width the tree is built for, which measures the wrapper, and again
    /// where it is laid out.
    private static func tableWrapper(
        around table: BlockBox,
        captions: [(box: BlockBox, bottom: Bool)],
        containerWidth: CGFloat,
        config: BrowserLayoutConfig
    ) -> BlockBox {
        let style = table.style
        var wrapperStyle = anonymousBlockStyle(inheriting: style)
        wrapperStyle.marginTop = style.marginTop; wrapperStyle.marginRight = style.marginRight
        wrapperStyle.marginBottom = style.marginBottom; wrapperStyle.marginLeft = style.marginLeft
        table.style.marginTop = .px(0); table.style.marginRight = .px(0)
        table.style.marginBottom = .px(0); table.style.marginLeft = .px(0)
        // Where the box goes is the wrapper's too, and the page breaks before and after it: a
        // caption above the table, or below it, goes with it.
        wrapperStyle.cssFloat = style.cssFloat; wrapperStyle.cssClear = style.cssClear
        table.style.cssFloat = .none; table.style.cssClear = .none
        wrapperStyle.breaksPageBefore = style.breaksPageBefore
        table.style.breaksPageBefore = false
        wrapperStyle.breaksPageAfter = style.breaksPageAfter
        table.style.breaksPageAfter = false
        // A table is at least as wide as its captions' narrowest (WebKit
        // `RenderTable::computePreferredLogicalWidths`): S025's two one-letter
        // cells under a long caption widen to its longest word, sharing the
        // room by their content (`TableLayout.distribute`).
        let sizing = TableWrapperSizing(
            width: style.width, minWidth: style.minWidth, maxWidth: style.maxWidth,
            narrowest: captions.map { captionMinimumWidth(of: $0.box, containerWidth: containerWidth, config: config) }
                .max() ?? 0)
        let margins = [wrapperStyle.marginLeft, wrapperStyle.marginRight].reduce(CGFloat(0)) {
            $0 + (config.resolve($1, emBase: style.fontSize, percentBase: containerWidth) ?? 0)
        }
        // The wrapper and the captions take the width that results, so the
        // table keeps no limits of its own to apply again.
        table.style.minWidth = nil; table.style.maxWidth = nil
        var wrapperSizing: TableWrapperSizing?
        if let widths = sizing.widths(table: style, preferred: table.shrinkToFitContentWidth, wrapperMargins: margins,
                                      containerWidth: containerWidth, rootFontSize: config.rootFontSize,
                                      viewportWidth: config.layoutViewport?.width,
                                      viewportHeight: config.layoutViewport?.height) {
            table.style.width = .px(widths.table)
            wrapperStyle.width = .px(widths.wrapper)
            wrapperSizing = sizing
        }
        let children = captions.filter { !$0.bottom }.map(\.box) + [table] + captions.filter(\.bottom).map(\.box)
        // From outside it is the table (`TableLayout.layOut` lays it out).
        wrapperStyle.display = .table
        let wrapper = BlockBox(style: wrapperStyle, boxType: .block, children: children)
        wrapper.isTableWrapper = true
        wrapper.tableWrapperSizing = wrapperSizing
        wrapper.debugNodeID = table.debugNodeID
        return wrapper
    }

    /// A caption's narrowest border box: its own width when it has one, else
    /// its longest unbreakable piece.
    private static func captionMinimumWidth(of caption: BlockBox, containerWidth: CGFloat,
                                            config: BrowserLayoutConfig) -> CGFloat {
        let style = caption.style
        let chrome = horizontalExtras(of: style, percentBase: containerWidth, config: config)
            - (config.resolve(style.marginLeft, emBase: style.fontSize, percentBase: containerWidth) ?? 0)
            - (config.resolve(style.marginRight, emBase: style.fontSize, percentBase: containerWidth) ?? 0)
        if case .percent = style.width {} else if let own = config.resolve(style.width, emBase: style.fontSize, percentBase: containerWidth) {
            return own + (style.boxSizingBorderBox ? 0 : chrome)
        }
        let env = FlexLayout.Environment(
            rootFontSize: config.rootFontSize, textWritingMode: config.writingMode, sourceText: "",
            fontResolver: config.fontResolver, cjkTypographyStyle: nil, fragmentHeight: nil,
            viewportHeight: nil, viewportWidth: nil, viewport: nil)
        return FlexLayout.minContentWidth(of: caption, containerWidth: containerWidth, env: env) + chrome
    }

    /// A caption is a block container of its own (CSS 2.1 §17.4).
    private static func buildTableCaption(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        var style = node.style
        style.display = .block
        let block = ComputedStyleNode(
            tag: node.tag, semanticElement: node.semanticElement,
            style: style, children: node.children, nodeID: node.nodeID,
            linkTarget: node.linkTarget, anchorID: node.anchorID,
            listItemOrdinal: node.listItemOrdinal
        )
        return buildBlockInternal(
            for: block, config: config, containerWidth: containerWidth,
            sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount
        )
    }

    /// The columns a column group gives the table: one per column element in
    /// it, as many as each one's `span`, or as many as its own `span` when it
    /// holds none (HTML §4.9.3, §4.9.4).
    private static func appendTableColumns(ofGroup group: ComputedStyleNode, to styles: inout TableColumnStyles) {
        let columns = group.children.compactMap { child -> ComputedStyleNode? in
            guard case .element(let element) = child, element.style.display == .tableColumn else { return nil }
            return element
        }
        guard !columns.isEmpty else {
            styles.append(TableColumnStyle(column: nil, group: group.style), columns: columnSpan(of: group))
            return
        }
        for column in columns {
            styles.append(TableColumnStyle(column: column.style, group: group.style), columns: columnSpan(of: column))
        }
    }

    /// `span`: a valid integer from 1 to 1000, else 1 (HTML §4.9.4).
    private static func columnSpan(of node: ComputedStyleNode) -> Int {
        guard let raw = node.semanticElement?.attribute("span"),
              let value = Int(raw.trimmingCharacters(in: .whitespaces)), value > 0 else { return 1 }
        return min(value, 1000)
    }

    private static func buildTableRowGroup(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        var anchorStack: [String] = []
        registerAnchors(&anchorStack, ownID: node.anchorID, anchors: &anchors, at: sourceText.currentOffset)
        var rows: [BlockBox] = []
        for child in node.children {
            guard case .element(let element) = child, element.style.display == .tableRow else { continue }
            rows.append(buildTableRow(
                for: element, config: config, containerWidth: containerWidth,
                sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount
            ))
        }
        let box = BlockBox(style: tableStructureStyle(node.style), boxType: .block, children: rows)
        box.tableOwnBorders = CollapsedTableBorders.Sides(node.style)
        moveBackgroundToCells(of: box)
        Self.attachDebugIdentity(box, node: node)
        return box
    }

    private static func buildTableRow(
        for node: ComputedStyleNode,
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) -> BlockBox {
        var anchorStack: [String] = []
        registerAnchors(&anchorStack, ownID: node.anchorID, anchors: &anchors, at: sourceText.currentOffset)
        var cells: [BlockBox] = []
        for child in node.children {
            guard case .element(let element) = child, element.style.display == .tableCell else { continue }
            var cellStyle = element.style
            // Margins do not apply to table cells (CSS 2.1 §17.5).
            cellStyle.marginTop = .px(0); cellStyle.marginRight = .px(0)
            cellStyle.marginBottom = .px(0); cellStyle.marginLeft = .px(0)
            let adjusted = ComputedStyleNode(
                tag: element.tag, semanticElement: element.semanticElement,
                style: cellStyle, children: element.children, nodeID: element.nodeID,
                linkTarget: element.linkTarget, anchorID: element.anchorID,
                listItemOrdinal: element.listItemOrdinal
            )
            let cell = buildBlockInternal(
                for: adjusted, config: config, containerWidth: containerWidth,
                sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader,
                boxCount: &boxCount
            )
            cell.tableColspan = tableColspan(of: element)
            cell.tableRowspan = tableRowspan(of: element)
            cells.append(cell)
        }
        var rowStyle = tableStructureStyle(node.style)
        // A row's height is a minimum for it (CSS 2.1 §17.5.3).
        rowStyle.height = node.style.height
        let box = BlockBox(style: rowStyle, boxType: .block, children: cells)
        box.tableOwnBorders = CollapsedTableBorders.Sides(node.style)
        moveBackgroundToCells(of: box)
        Self.attachDebugIdentity(box, node: node)
        return box
    }

    /// A row's or row group's background is painted by its cells, each under
    /// itself (`BlockBox.tablePartBackground`).
    private static func moveBackgroundToCells(of box: BlockBox) {
        guard box.style.backgroundColor != nil || box.style.backgroundImage != nil else { return }
        box.tablePartBackground = [box.style]
        box.style.backgroundColor = nil
        box.style.backgroundImage = nil
    }

    /// Rows and row groups take no margins, padding or borders in the separated
    /// model; their backgrounds are their cells' (`moveBackgroundToCells`).
    private static func tableStructureStyle(_ style: ComputedStyle) -> ComputedStyle {
        var style = style
        style.marginTop = .px(0); style.marginRight = .px(0)
        style.marginBottom = .px(0); style.marginLeft = .px(0)
        style.paddingTop = .px(0); style.paddingRight = .px(0)
        style.paddingBottom = .px(0); style.paddingLeft = .px(0)
        style.borderTopWidth = 0; style.borderRightWidth = 0
        style.borderBottomWidth = 0; style.borderLeftWidth = 0
        style.width = .auto; style.height = .auto
        return style
    }

    /// `colspan`, from 1 to 1000 (HTML §4.9.11; WebKit `HTMLTableCellElement::colSpan`).
    private static func tableColspan(of node: ComputedStyleNode) -> Int {
        guard let raw = node.semanticElement?.attribute("colspan"),
              let value = Int(raw.trimmingCharacters(in: .whitespaces)) else { return 1 }
        return min(max(1, value), 1000)
    }

    /// `rowspan`, from 1 to 65534. WebKit takes 0 as 1 (`HTMLTableCellElement::
    /// rowSpan`), not as the rest of the row group as HTML has it.
    private static func tableRowspan(of node: ComputedStyleNode) -> Int {
        guard let raw = node.semanticElement?.attribute("rowspan"),
              let value = Int(raw.trimmingCharacters(in: .whitespaces)) else { return 1 }
        return min(max(1, value), 65534)
    }

    /// Places every cell in the table's grid of slots (HTML "forming a table"):
    /// a cell takes the first slot of its row that no cell above covers, and
    /// covers its column span by its row span. A row span ends with its row
    /// group, as WebKit lays it out (the rows it adds past the end have no
    /// height and no spacing); consecutive bare rows are one group. Returns the
    /// number of columns.
    private static func assignTableGrid(groups: [BlockBox]) -> Int {
        var sections: [[BlockBox]] = []
        var bareRows: [BlockBox] = []
        for group in groups {
            if group.style.display == .tableRow { bareRows.append(group); continue }
            if !bareRows.isEmpty { sections.append(bareRows); bareRows = [] }
            sections.append(group.children)
        }
        if !bareRows.isEmpty { sections.append(bareRows) }
        var columnCount = 0
        for rows in sections {
            // Cells from rows above that reach this one, by the columns they
            // cover and the last row they cover: as many as there are such
            // cells, never one entry per column, which colspan can make a
            // hundred thousand.
            var reaching: [(columns: Range<Int>, through: Int)] = []
            for (rowIndex, row) in rows.enumerated() {
                reaching.removeAll { $0.through < rowIndex }
                reaching.sort { $0.columns.lowerBound < $1.columns.lowerBound }
                var cursor = 0, next = 0
                var started: [(columns: Range<Int>, through: Int)] = []
                for cell in row.children {
                    // The cursor only moves right: past every column a cell above covers.
                    while next < reaching.count, reaching[next].columns.lowerBound <= cursor {
                        cursor = max(cursor, reaching[next].columns.upperBound)
                        next += 1
                    }
                    let span = max(1, cell.tableColspan)
                    cell.tableRowspan = min(max(1, cell.tableRowspan), rows.count - rowIndex)
                    cell.tableColumnIndex = cursor
                    if cell.tableRowspan > 1 {
                        started.append((cursor..<(cursor + span), rowIndex + cell.tableRowspan - 1))
                    }
                    cursor += span
                    columnCount = max(columnCount, cursor)
                }
                reaching += started
            }
        }
        return columnCount
    }

    /// A cell's border-box max-content width: its explicit width when given,
    /// else the widest unwrapped line of its content, plus padding and borders.
    private static func tableCellMaxContentWidth(
        of box: BlockBox,
        available: CGFloat,
        config: BrowserLayoutConfig
    ) -> CGFloat {
        let style = box.style
        let extras = horizontalExtras(of: style, percentBase: available, config: config)
        if let attachment = box.imageAttachment {
            return naturalInlineSize(of: attachment, config: config) + extras
        }
        // A table in the cell: its columns' preferred width, a percentage
        // being of the cell this measure decides.
        switch style.width {
        case .auto, .percent:
            if let preferred = tablePreferredContentWidth(of: box, config: config) { return preferred + extras }
        default: break
        }
        // A percentage is of the table's width, which this measure decides: the
        // box counts as wide as its content (WebKit `AutoTableLayout`).
        if case .percent = style.width {} else if let explicit = config.resolve(style.width, emBase: style.fontSize, percentBase: available) {
            return max(explicit, 0) + extras
        }
        var indent: CGFloat = 0
        if box.ownsFirstFormattedLine, case .length(let length) = style.textIndent {
            indent = config.resolve(length, emBase: style.fontSize, percentBase: available) ?? 0
        }
        let own = maxInlineWidth(box.inlineRuns, indent: indent, available: available, config: config)
        let kids = box.children.map { tableCellMaxContentWidth(of: $0, available: available, config: config) }.max() ?? 0
        return max(own, kids) + extras
    }

    /// A cell's narrowest border box: its longest unbreakable piece, never its
    /// own width.
    private static func tableCellMinContentWidth(of cell: BlockBox, available: CGFloat,
                                                 config: BrowserLayoutConfig) -> CGFloat {
        if let attachment = cell.imageAttachment {
            return attachment.usedSize.width + horizontalExtras(of: cell.style, percentBase: available, config: config)
        }
        let env = FlexLayout.Environment(
            rootFontSize: config.rootFontSize, textWritingMode: config.writingMode, sourceText: "",
            fontResolver: config.fontResolver, cjkTypographyStyle: nil, fragmentHeight: nil,
            viewportHeight: nil, viewportWidth: nil, viewport: nil)
        let ownWidth = cell.style.width
        cell.style.width = .auto
        defer { cell.style.width = ownWidth }
        return FlexLayout.minContentWidth(of: cell, containerWidth: available, env: env)
            + horizontalExtras(of: cell.style, percentBase: available, config: config)
    }

    /// Per-column max-content widths on the cell border-box basis (CSS 2.1
    /// §17.5.2.2 automatic layout). Single-column cells contribute their
    /// explicit width or their measured content width; spanning cells then
    /// distribute any deficit equally across their non-explicit columns. A
    /// column element's `width` is the width of the column's cells (WebKit
    /// `RenderTableCell::styleOrColLogicalWidth`), border box included: the
    /// column is at least that wide, and sized by it.
    private static func measureTableColumns(
        groups: [BlockBox],
        columnCount: Int,
        columnStyles: TableColumnStyles,
        available: CGFloat,
        config: BrowserLayoutConfig
    ) -> (widths: [CGFloat], kinds: [TableColumnKind]) {
        var rows: [BlockBox] = []
        for group in groups {
            if group.style.display == .tableRow {
                rows.append(group)
            } else {
                rows.append(contentsOf: group.children)
            }
        }
        guard columnCount > 0 else { return ([], []) }
        var columns = [CGFloat](repeating: 0, count: columnCount)
        var kinds = [TableColumnKind](repeating: .auto, count: columnCount)
        func kind(of width: CSSLength) -> TableColumnKind? {
            switch width {
            case .auto: return nil
            case .percent(let fraction): return .percent(fraction)
            default: return .fixed
            }
        }
        // Gathered over every row before a column is decided, so the order of
        // the rows does not matter.
        var elementKinds = [TableColumnKind?](repeating: nil, count: columnCount)
        var elementWidths = [CGFloat](repeating: 0, count: columnCount)
        for (range, style) in columnStyles.ranges(below: columnCount) {
            guard let width = style.width, let sized = kind(of: width) else { continue }
            // A percentage is taken of the table's width when it is laid out
            // (`TableLayout.distribute`); until then the column is its content.
            let resolved = sized == .fixed ? config.resolve(width, emBase: (style.column ?? style.group)?.fontSize ?? config.rootFontSize, percentBase: available) : nil
            for index in range {
                elementKinds[index] = sized
                elementWidths[index] = max(0, resolved ?? 0)
            }
        }
        var cellKinds = [TableColumnKind?](repeating: nil, count: columnCount)
        var widest = [CGFloat](repeating: 0, count: columnCount)
        var spanned: [(column: Int, span: Int, width: CGFloat)] = []
        for row in rows {
            for cell in row.children {
                let cursor = cell.tableColumnIndex
                let span = min(cell.tableColspan, columnCount - cursor)
                let width = tableCellMaxContentWidth(of: cell, available: available, config: config)
                if span == 1 {
                    // A percentage over a length; the larger percentage of two.
                    switch (cellKinds[cursor], kind(of: cell.style.width)) {
                    case (_, nil): break
                    case (.percent(let had)?, .percent(let new)?): cellKinds[cursor] = .percent(max(had, new))
                    case (.percent?, _): break
                    case (_, let new): cellKinds[cursor] = new
                    }
                    widest[cursor] = max(widest[cursor], width)
                } else if span > 1 {
                    spanned.append((cursor, span, width))
                }
            }
        }
        for index in 0..<columnCount {
            if let own = cellKinds[index] {
                // A cell's own width sizes the column over its column element's:
                // the widest of the cells' widths and contents.
                kinds[index] = own
                columns[index] = widest[index]
            } else if let element = elementKinds[index] {
                // In a column a column element gave a length, a cell of no width
                // of its own is as wide as the column.
                kinds[index] = element
                columns[index] = element == .fixed ? elementWidths[index] : widest[index]
            } else {
                columns[index] = widest[index]
            }
        }
        // A length never makes a column narrower than what its cells cannot
        // break: WebKit's column is the larger of the two (`AutoTableLayout::
        // recalcColumn`, `maxLogicalWidth = max(minLogicalWidth, width)`).
        if kinds.contains(.fixed) {
            for row in rows {
                for cell in row.children where cell.tableColspan == 1 && cell.tableColumnIndex < columnCount {
                    let index = cell.tableColumnIndex
                    guard kinds[index] == .fixed else { continue }
                    columns[index] = max(columns[index], tableCellMinContentWidth(of: cell, available: available, config: config))
                }
            }
        }
        for entry in spanned.sorted(by: { $0.span < $1.span }) {
            let current = (entry.column..<(entry.column + entry.span)).reduce(0) { $0 + columns[$1] }
            guard entry.width > current else { continue }
            let autoColumns = (entry.column..<(entry.column + entry.span)).filter { kinds[$0] == .auto }
            guard !autoColumns.isEmpty else { continue }
            let share = (entry.width - current) / CGFloat(autoColumns.count)
            for column in autoColumns { columns[column] += share }
        }
        return (columns, kinds)
    }

    // MARK: - Inline gathering

    /// Takes a block met inside inline content out to the enclosing block
    /// container: closes the pending runs into an anonymous block, then builds
    /// the block, both in document order.
    typealias BlockHoist = (
        _ block: ComputedStyleNode,
        _ runs: inout [InlineRun],
        _ sourceText: inout SourceTextBuilder,
        _ anchors: inout [String: Int],
        _ anchorStack: inout [String],
        _ boxCount: inout Int
    ) -> Void

    /// Whether `child` is an `rt` or `rp` of a ruby the layout sets as inline content (one
    /// `HorizontalRubySupport.structures` does not take): whatever its `display`, a reading
    /// is no source text and an `rp` shows nothing, so a block or inline-block one is not
    /// built as a box of its own, which would put its reading in the source.
    /// Whether the layout sets a ruby as ruby (`HorizontalRubySupport.structures`). Out of the
    /// recursive builders, so the structures it reads take no room in their frames.
    @inline(never)
    private static func setsAsRuby(_ node: ComputedStyleNode) -> Bool {
        HorizontalRubySupport.structures(for: node) != nil
    }

    /// Whether a group holds nothing yet but an inside list marker (`appendTextNode`).
    @inline(never)
    private static func holdsOnlyListMarkers(_ runs: [InlineRun]) -> Bool { runs.allSatisfy(\.isListMarker) }

    @inline(never)
    private static func isReadingOfLaidOutRuby(_ child: ComputedStyleNode, in parent: ComputedStyleNode) -> Bool {
        parent.tag == "ruby" && (child.tag == "rt" || child.tag == "rp") && child.style.display != .none
    }

    @inline(never)
    private static func appendReadingOfLaidOutRuby(_ node: ComputedStyleNode, to runs: inout [InlineRun], at offset: Int) {
        guard node.tag == "rt" else { return }
        appendReadingAsText(node, to: &runs, at: offset)
    }

    private static func collectInline(
        _ node: ComputedStyleNode,
        into runs: inout [InlineRun],
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int,
        hoist: BlockHoist
    ) {
        // A ruby the layout cannot set as ruby (`HorizontalRubySupport.structures`) is laid
        // out as the inline element it is: its base text runs on the line, an `rp` shows
        // nothing (html.css), and a reading follows its base in its own small type. The
        // reading holds no source text, as a ruby's never does, so positions stay where a
        // later release that sets the ruby would put them.
        if node.tag == "rp" { return }
        if node.tag == "rt" {
            appendReadingAsText(node, to: &runs, at: sourceText.currentOffset)
            return
        }
        var localStack = anchorStack
        if let anchor = node.anchorID { localStack.append(anchor) }
        // A block child splits this inline box into pieces. Each piece keeps the
        // box's decoration; the start edge goes on the first, the end edge on the last.
        var firstRun = runs.count
        var sourceStart = sourceText.currentOffset
        var opensBox = true
        func closePiece(closesBox: Bool, runs: inout [InlineRun], sourceEnd: Int) {
            guard runs.count > firstRun else { return }
            preserveInlineDecoration(node, firstRun: firstRun, sourceStart: sourceStart,
                sourceEnd: sourceEnd, runs: &runs, opensBox: opensBox, closesBox: closesBox,
                rootFontSize: config.rootFontSize, containerWidth: containerWidth)
            opensBox = false
        }
        func split(
            _ block: ComputedStyleNode,
            runs: inout [InlineRun],
            sourceText: inout SourceTextBuilder,
            anchors: inout [String: Int],
            anchorStack: inout [String],
            boxCount: inout Int
        ) {
            closePiece(closesBox: false, runs: &runs, sourceEnd: sourceText.currentOffset)
            hoist(block, &runs, &sourceText, &anchors, &anchorStack, &boxCount)
            firstRun = runs.count
            sourceStart = sourceText.currentOffset
        }
        defer { closePiece(closesBox: true, runs: &runs, sourceEnd: sourceText.currentOffset) }
        // html.css `q::before { content: open-quote }` and `q::after { content:
        // close-quote }`: marks in the q's own style that take their room on
        // the line but hold no source text, so reading positions, search and
        // selection never meet them.
        let quote = node.tag == "q"
            ? QuoteMarks.pair(node.style.quotes ?? QuoteMarks.pairs(forLanguage: node.style.language),
                              depth: node.style.quoteDepth - 1)
            : nil
        if let mark = quote?.open, !mark.isEmpty {
            runs.append(generatedTextRun(mark, node: node, at: sourceText.currentOffset))
        }
        defer {
            if let mark = quote?.close, !mark.isEmpty {
                runs.append(generatedTextRun(mark, node: node, at: sourceText.currentOffset))
            }
        }
        for child in node.children {
            switch child {
            case .text(let raw):
                appendTextNode(
                    raw, style: node.style, nodeID: node.nodeID, link: node.linkTarget,
                    combinesUpright: config.writingMode == .verticalRTL,
                    to: &runs, sourceText: &sourceText, anchors: &anchors, anchorStack: &localStack
                )
            case .element(let elementNode):
                if elementNode.tag == "br" {
                    let range = sourceText.append("\n")
                    runs.append(InlineRun(
                        text: "\n", style: elementNode.style,
                        sourceRange: range, nodeID: elementNode.nodeID,
                        linkTarget: elementNode.linkTarget, isHardBreak: true
                    ))
                } else if let element = elementNode.semanticElement,
                          let svgSource = Self.svgWrappedImageSource(element) {
                    registerAnchors(&localStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    appendSVGImageRun(elementNode, source: svgSource, to: &runs,
                                      sourceText: &sourceText, imageLoader: imageLoader)
                } else if let element = elementNode.semanticElement, element.svgRenderability == .empty {
                    registerAnchors(&localStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    appendEmptySVGRun(elementNode, element: element, to: &runs, sourceText: &sourceText)
                } else if elementNode.tag == "img" {
                    registerAnchors(&localStack, ownID: elementNode.anchorID,
                                    anchors: &anchors, at: sourceText.currentOffset)
                    appendImageRun(elementNode, to: &runs, sourceText: &sourceText,
                                   imageLoader: imageLoader)
                } else if elementNode.tag == "ruby", setsAsRuby(elementNode) {
                    appendRubyRun(
                        elementNode,
                        to: &runs,
                        sourceText: &sourceText,
                        anchors: &anchors,
                        anchorStack: &localStack,
                        combinesUpright: config.writingMode == .verticalRTL,
                        imageLoader: imageLoader
                    )
                } else if isReadingOfLaidOutRuby(elementNode, in: node) {
                    appendReadingOfLaidOutRuby(elementNode, to: &runs, at: sourceText.currentOffset)
                } else if splitsInlineBox(elementNode.style) {
                    split(elementNode, runs: &runs, sourceText: &sourceText,
                          anchors: &anchors, anchorStack: &localStack, boxCount: &boxCount)
                } else if formsAtomicInline(elementNode.style) {
                    appendInlineBlockRun(
                        elementNode, to: &runs, config: config,
                        containerWidth: containerWidth,
                        sourceText: &sourceText, anchors: &anchors, anchorStack: &localStack,
                        imageLoader: imageLoader, boxCount: &boxCount
                    )
                } else if elementNode.style.display == .none {
                    continue
                } else {
                    collectInline(
                        elementNode, into: &runs, config: config,
                        containerWidth: containerWidth,
                        sourceText: &sourceText, anchors: &anchors,
                        anchorStack: &localStack, imageLoader: imageLoader,
                        boxCount: &boxCount, hoist: split
                    )
                }
            }
        }
        // Ids still pending — this element's own when it holds no text, an empty `<a id>` —
        // register at the next content, as an ancestor's do. `localStack` began as the
        // ancestors' stack and was cleared each time it registered, so it is exactly what is
        // still pending.
        anchorStack = localStack
    }

    /// A reading of a ruby the layout cannot set as ruby, as text on the line after its base:
    /// each of its text nodes in its own style, white space collapsed, no source text. A
    /// picture in it is left out (a reading's picture holds no source text either).
    private static func appendReadingAsText(_ node: ComputedStyleNode, to runs: inout [InlineRun], at offset: Int) {
        guard !node.style.isHidden, node.style.display != .none else { return }
        for child in node.children {
            switch child {
            case .text(let raw):
                let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !text.isEmpty { runs.append(generatedTextRun(text, node: node, at: offset)) }
            case .element(let element):
                if element.tag != "rp" { appendReadingAsText(element, to: &runs, at: offset) }
            }
        }
    }

    /// An inside marker (`list-style-position: inside`), as the text that opens the list
    /// item's first line: the counter and its suffix (`1. `), or the bullet's character and a
    /// space where WebKit draws its own shape (`ListMarkerBullet`). Generated, so it holds no
    /// source text. A first child that is a block leaves the marker on a line of its own.
    /// Admission still reports the chapter (`UnsupportedFeature.listMarker`): the bullet is a
    /// character, not WebKit's shape.
    private static func insideMarkerText(of node: ComputedStyleNode) -> String? {
        let style = node.style
        guard style.isListItem, style.listStylePosition == .inside, !style.isHidden,
              let text = ListMarkerText(type: style.listStyleType, ordinal: node.listItemOrdinal ?? 1)
        else { return nil }
        switch text {
        case .counter: return text.string
        case .bullet(.disc): return "\u{2022} "
        case .bullet(.circle): return "\u{25E6} "
        case .bullet(.square): return "\u{25AA} "
        }
    }

    /// The inside marker that opens a list item's first line, if it has one. Out of
    /// `buildBlockInternal`, which recurses once a level: a run built there would take
    /// its room in every level's frame.
    @inline(never)
    private static func appendInsideMarker(of node: ComputedStyleNode, to runs: inout [InlineRun], at offset: Int) {
        guard let marker = insideMarkerText(of: node) else { return }
        runs.append(generatedTextRun(marker, node: node, at: offset, kind: .listMarker))
    }

    /// Text that the style generates, with no source of its own: an empty
    /// source range where it stands.
    private static func generatedTextRun(_ text: String, node: ComputedStyleNode, at offset: Int,
                                         kind: InlineRun.GeneratedText = .content) -> InlineRun {
        var run = InlineRun(text: text, style: node.style, sourceRange: NSRange(location: offset, length: 0),
                            nodeID: node.nodeID, linkTarget: node.linkTarget)
        run.generated = kind
        return run
    }

    private static func preserveInlineDecoration(
        _ node: ComputedStyleNode, firstRun: Int, sourceStart: Int,
        sourceEnd: Int, runs: inout [InlineRun], opensBox: Bool = true, closesBox: Bool = true,
        rootFontSize: CGFloat, containerWidth: CGFloat
    ) {
        let style = node.style
        // A box in a right-to-left block starts at the right (`InlineLayout.edgeIsLeft`).
        let startLeft = InlineLayout.edgeIsLeft(style, isStart: true)
        func paints(left: Bool) -> Bool {
            left ? style.paddingLeft != .px(0) || style.borderLeftWidth > 0
                : style.paddingRight != .px(0) || style.borderRightWidth > 0
        }
        let startEdge = opensBox && paints(left: startLeft)
        let endEdge = closesBox && paints(left: !startLeft)
        // A horizontal margin takes room on the line and paints nothing (CSS 2.1 §10.3.1,
        // §8.3); it sits on the box's first and last pieces only.
        func takesRoom(_ margin: CSSLength) -> Bool {
            InlineLayout.inlineMargin(margin, style: style, rootFontSize: rootFontSize, percentBase: containerWidth) > 0
        }
        let startMargin = opensBox && takesRoom(startLeft ? style.marginLeft : style.marginRight)
        let endMargin = closesBox && takesRoom(startLeft ? style.marginRight : style.marginLeft)
        let hasPaint = style.backgroundColor != nil || style.backgroundImageSource != nil || style.borderTopWidth > 0
            || style.borderBottomWidth > 0 || startEdge || endEdge
        guard hasPaint || startMargin || endMargin else { return }
        let decoration = hasPaint ? InlineDecoration(nodeID: node.nodeID, style: style,
            sourceRange: NSRange(location: sourceStart, length: sourceEnd - sourceStart)) : nil
        if let decoration {
            for index in firstRun..<runs.count {
                runs[index].inlineDecorations.insert(decoration, at: 0)
            }
        }
        // U+FFFC reserves the shaped-only margin, border and padding. U+2060 joins each
        // edge to its adjacent glyph so the edge cannot be orphaned on a wrapped line.
        func edge(_ isStart: Bool) -> InlineRun {
            var run = InlineRun(text: isStart ? "\u{FFFC}\u{2060}" : "\u{2060}\u{FFFC}", style: style,
                sourceRange: NSRange(location: isStart ? sourceStart : sourceEnd, length: 0),
                nodeID: node.nodeID, linkTarget: node.linkTarget)
            run.inlineDecorations = decoration.map { [$0] } ?? []
            run.decorationEdge = isStart
            return run
        }
        if endEdge || endMargin { runs.append(edge(false)) }
        if startEdge || startMargin { runs.insert(edge(true), at: firstRun) }
    }

    // MARK: - Anchor registration

    /// Binds the pending `id`s to the source offset where their content starts,
    /// then clears the stack. The single registration point for
    /// `charOffset(forSpine:fragment:)` — TOC entries, search results, restored
    /// reading positions and link targets all read the same map.
    ///
    /// Also called for replaced elements (Phase 3A). Registering only at text
    /// used to lose every id whose element contains no text of its own, and the
    /// 多看 footnote idiom is exactly that shape: the reference marker is
    /// `<a id="ref_1" href="#note_1"><img/></a>`, so "回到正文" resolved to a
    /// missing anchor and jumped to the top of the chapter instead of back to
    /// the sentence. `ownID` covers an id on the replaced element itself, which
    /// no ancestor stack can carry.
    private static func registerAnchors(
        _ anchorStack: inout [String],
        ownID: String? = nil,
        anchors: inout [String: Int],
        at offset: Int
    ) {
        if let ownID, anchors[ownID] == nil {
            anchors[ownID] = offset
        }
        guard !anchorStack.isEmpty else { return }
        for id in anchorStack where anchors[id] == nil {
            anchors[id] = offset
        }
        anchorStack.removeAll()
    }

    // MARK: - Run creation

    private static func appendTextNode(
        _ raw: String,
        style: ComputedStyle,
        nodeID: Int,
        link: String?,
        combinesUpright: Bool,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String]
    ) {
        let collapsed = InlineLayout.collapseText(raw, mode: style.whiteSpace)
        guard !collapsed.isEmpty else { return }
        let isWhitespaceOnly = collapsed.allSatisfy { $0 == " " || $0 == "\t" }
        if isWhitespaceOnly && holdsOnlyListMarkers(runs) {
            // Leading whitespace at a group start (e.g. pretty-printed XHTML
            // between block siblings): dropped, never rendered. An inside list
            // marker does not count, so the source is the same whatever the
            // marker's position.
            return
        }
        if !isWhitespaceOnly {
            registerAnchors(&anchorStack, anchors: &anchors, at: sourceText.currentOffset)
        }
        let range = sourceText.append(collapsed)
        func collapses(_ mode: WhiteSpaceMode) -> Bool { mode == .normal || mode == .nowrap || mode == .preLine }
        let collapsesLeadingSpace = collapses(style.whiteSpace) && collapsed.hasPrefix(" ")
            && runs.last(where: { $0.decorationEdge == nil }).map {
                !$0.isAtomicUnit && !$0.isGeneratedText && collapses($0.style.whiteSpace) && $0.text.hasSuffix(" ")
            } == true
        // Authored 縦中横 in vertical text: each combined part keeps its characters in
        // sourceText and becomes one upright cell, like a ruby base.
        let segments = combinesUpright && !isWhitespaceOnly
            ? style.textCombineUpright.segments(of: collapsed) : [(text: collapsed, combined: false)]
        guard segments.contains(where: \.combined) else {
            var run = InlineRun(
                text: collapsed, style: style,
                sourceRange: range, nodeID: nodeID, linkTarget: link
            )
            run.zeroWidthLead = collapsesLeadingSpace ? .collapsedSpace : .none
            runs.append(run)
            return
        }
        var location = range.location
        for segment in segments {
            let part = NSRange(location: location, length: (segment.text as NSString).length)
            location = NSMaxRange(part)
            if segment.combined {
                runs.append(InlineRun(
                    text: "\u{FFFC}", style: style, sourceRange: part, nodeID: nodeID, linkTarget: link,
                    combined: CombinedUprightUnit(text: segment.text, style: style, sourceRange: part,
                                                  nodeID: nodeID, linkTarget: link)
                ))
            } else {
                var run = InlineRun(text: segment.text, style: style, sourceRange: part, nodeID: nodeID, linkTarget: link)
                run.zeroWidthLead = collapsesLeadingSpace && part.location == range.location ? .collapsedSpace : .none
                runs.append(run)
            }
        }
    }

    /// Builds an inline-block's content as its own block container and puts it
    /// on the line as one run. The content's text joins the chapter source in
    /// document order like any other, so the run's range spans it: an offset
    /// inside the box (an anchor, a search hit, a reading position) resolves to
    /// the line the box sits on.
    private static func appendInlineBlockRun(
        _ node: ComputedStyleNode,
        to runs: inout [InlineRun],
        config: BrowserLayoutConfig,
        containerWidth: CGFloat,
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String],
        imageLoader: (String) -> PlatformImage?,
        boxCount: inout Int
    ) {
        // Ids waiting for content, and the box's own (it may hold no text), bind where the box starts.
        registerAnchors(&anchorStack, ownID: node.anchorID, anchors: &anchors, at: sourceText.currentOffset)
        let start = sourceText.currentOffset
        let box = buildOwnBox(
            for: node, config: config, containerWidth: containerWidth,
            sourceText: &sourceText, anchors: &anchors, imageLoader: imageLoader, boxCount: &boxCount
        )
        box.isInlineBlock = true
        if case .auto = node.style.width {
            box.shrinkToFitContentWidth = maxContentWidth(of: box, available: containerWidth, config: config)
        }
        runs.append(InlineRun(
            text: "\u{FFFC}", style: node.style,
            sourceRange: NSRange(location: start, length: sourceText.currentOffset - start),
            nodeID: node.nodeID, linkTarget: node.linkTarget,
            inlineBlock: box
        ))
    }

    private static func appendRubyRun(
        _ node: ComputedStyleNode,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String],
        combinesUpright: Bool,
        imageLoader: (String) -> PlatformImage?
    ) {
        // Callers send only a ruby with structures; any other is laid out inline (`collectInline`).
        guard let structures = HorizontalRubySupport.structures(for: node) else { return }

        for structure in structures {
            var baseRuns: [InlineRun] = []
            var inner: [RubyInnerAnnotation] = []
            var localAnchors = anchorStack
            if let own = node.anchorID { localAnchors.append(own) }
            let baseStart = sourceText.currentOffset
            collectRubyBase(
                structure.baseChildren,
                inheritedNode: node,
                runs: &baseRuns,
                inner: &inner,
                sourceText: &sourceText,
                anchors: &anchors,
                anchorStack: &localAnchors,
                combinesUpright: combinesUpright,
                imageLoader: imageLoader
            )
            let baseEnd = sourceText.currentOffset
            let pieces = baseRuns.map {
                RubyInlinePiece(
                    text: $0.text,
                    style: $0.style,
                    sourceRange: $0.sourceRange,
                    nodeID: $0.nodeID,
                    linkTarget: $0.linkTarget,
                    atomic: $0.atomic,
                    combined: $0.combined
                )
            }
            guard let first = pieces.first, let last = pieces.last else {
                // A base of pictures only, none of which loaded: nothing to set the reading
                // over. The pictures keep their characters of the source, undrawn, as a
                // missing picture elsewhere does (`appendImageRun`).
                func holdsPicture(_ children: [StyleTreeChild]) -> Bool {
                    children.contains { child in
                        guard case .element(let element) = child else { return false }
                        return HorizontalRubySupport.isBasePicture(element) || holdsPicture(element.children)
                    }
                }
                assert(holdsPicture(structure.baseChildren), "validated Ruby produced no base pieces")
                anchorStack.removeAll()
                continue
            }
            anchorStack.removeAll()

            var annotationPieces: [RubyAnnotationPiece] = []
            var lostPicture = false
            collectRubyAnnotation(
                structure.annotation.children,
                inheritedNode: structure.annotation,
                pieces: &annotationPieces,
                lostPicture: &lostPicture,
                combinesUpright: combinesUpright,
                imageLoader: imageLoader
            )
            annotationPieces = trimRubyAnnotationEdges(annotationPieces)
            // All the base took of the source: a picture that did not load keeps its character
            // there with no piece, and an anchor on it resolves into the ruby.
            let range = NSRange(
                location: min(baseStart, first.sourceRange.location),
                length: max(NSMaxRange(last.sourceRange), baseEnd) - min(baseStart, first.sourceRange.location)
            )
            var unit = RubyInlineUnit(
                base: pieces,
                annotation: RubyAnnotation(
                    pieces: annotationPieces,
                    lostPicture: lostPicture
                ),
                sourceRange: range,
                nodeID: node.nodeID,
                linkTarget: node.linkTarget,
                alignment: node.style.rubyAlign,
                position: structure.annotation.style.rubyPosition
            )
            unit.inner = inner
            runs.append(InlineRun(
                text: "\u{FFFC}",
                style: node.style,
                sourceRange: range,
                nodeID: node.nodeID,
                linkTarget: node.linkTarget,
                ruby: unit
            ))
        }
        // What follows the last reading (an `rtc`'s text among it) runs on the line as base
        // text with no reading (`HorizontalRubySupport.structures`).
        if let trailing = structures.last?.trailing, !trailing.isEmpty {
            var unused: [RubyInnerAnnotation] = []
            collectRubyBase(
                trailing, inheritedNode: node, runs: &runs, inner: &unused,
                sourceText: &sourceText, anchors: &anchors, anchorStack: &anchorStack,
                combinesUpright: combinesUpright, imageLoader: imageLoader
            )
        }
    }

    /// A ruby's base text, as runs; each inner ruby's base joins them and its annotation goes
    /// to `inner`, over the runs it covers.
    private static func collectRubyBase(
        _ children: [StyleTreeChild],
        inheritedNode: ComputedStyleNode,
        runs: inout [InlineRun],
        inner: inout [RubyInnerAnnotation],
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String],
        combinesUpright: Bool,
        imageLoader: (String) -> PlatformImage?
    ) {
        for child in children {
            switch child {
            case .text(let raw):
                appendRubyBaseText(raw, of: inheritedNode, combinesUpright: combinesUpright, to: &runs,
                                   sourceText: &sourceText, anchors: &anchors, anchorStack: &anchorStack)
            case .element(let element):
                guard element.tag != "rp" else { continue }
                if HorizontalRubySupport.isBasePicture(element) {
                    registerAnchors(&anchorStack, ownID: element.anchorID, anchors: &anchors,
                                    at: sourceText.currentOffset)
                    appendImageRun(element, to: &runs, sourceText: &sourceText, imageLoader: imageLoader)
                    continue
                }
                var nestedAnchors = anchorStack
                if let own = element.anchorID { nestedAnchors.append(own) }
                let structure = element.tag == "ruby" ? HorizontalRubySupport.innerRuby(element) : nil
                let start = runs.count
                collectRubyBase(
                    structure?.baseChildren ?? element.children,
                    inheritedNode: element,
                    runs: &runs,
                    inner: &inner,
                    sourceText: &sourceText,
                    anchors: &anchors,
                    anchorStack: &nestedAnchors,
                    combinesUpright: combinesUpright,
                    imageLoader: imageLoader
                )
                if let structure, runs.count > start {
                    appendInnerRubyAnnotation(of: structure, over: start..<runs.count, to: &inner,
                                              combinesUpright: combinesUpright, imageLoader: imageLoader)
                }
            }
        }
    }

    /// Authored 縦中横 in a vertical base is a cell of the base's line. Out of
    /// `collectRubyBase`, which recurses, for the style it copies (see `collectRubyAnnotation`).
    @inline(never)
    private static func appendRubyBaseText(
        _ raw: String,
        of node: ComputedStyleNode,
        combinesUpright: Bool,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder,
        anchors: inout [String: Int],
        anchorStack: inout [String]
    ) {
        appendTextNode(
            raw,
            style: node.style,
            nodeID: node.nodeID,
            link: node.linkTarget,
            combinesUpright: combinesUpright,
            to: &runs,
            sourceText: &sourceText,
            anchors: &anchors,
            anchorStack: &anchorStack
        )
    }

    /// An inner ruby's reading, over the base pieces it covers. Out of `collectRubyBase`,
    /// which recurses, for the pieces and styles it copies (see `collectRubyAnnotation`).
    @inline(never)
    private static func appendInnerRubyAnnotation(
        of structure: HorizontalRubyStructure,
        over covered: Range<Int>,
        to inner: inout [RubyInnerAnnotation],
        combinesUpright: Bool,
        imageLoader: (String) -> PlatformImage?
    ) {
        var pieces: [RubyAnnotationPiece] = []
        var lostPicture = false
        collectRubyAnnotation(structure.annotation.children, inheritedNode: structure.annotation,
                              pieces: &pieces, lostPicture: &lostPicture,
                              combinesUpright: combinesUpright, imageLoader: imageLoader)
        inner.append(RubyInnerAnnotation(
            pieces: covered,
            annotation: RubyAnnotation(pieces: trimRubyAnnotationEdges(pieces), lostPicture: lostPicture),
            position: structure.annotation.style.rubyPosition))
    }

    /// A reading's text, its gaiji and, in vertical text, its authored 縦中横 cells (measured,
    /// WKWebView iOS 27.2, the app's S037a: 12 combined over 十二, a gaiji after か sized by
    /// the reading's font). None of it is in the chapter's source.
    /// Recurses once per element in the reading, so it holds no style or piece of its own:
    /// an unoptimized build gives every copy of one a slot of its frame, and the CI
    /// toolchain's frame here was 270 KB, two levels of which overran a 512 KB stack
    /// unnoticed. What each child adds is built in the helpers below, whose frames are
    /// gone before the next level starts.
    private static func collectRubyAnnotation(
        _ children: [StyleTreeChild],
        inheritedNode: ComputedStyleNode,
        pieces: inout [RubyAnnotationPiece],
        lostPicture: inout Bool,
        combinesUpright: Bool,
        imageLoader: (String) -> PlatformImage?
    ) {
        for child in children {
            switch child {
            case .text(let raw):
                appendRubyAnnotationText(raw, of: inheritedNode, combinesUpright: combinesUpright, to: &pieces)
            case .element(let element):
                guard element.tag != "rp" else { continue }
                if HorizontalRubySupport.isBasePicture(element) {
                    appendRubyAnnotationPicture(element, imageLoader: imageLoader, to: &pieces, lostPicture: &lostPicture)
                    continue
                }
                collectRubyAnnotation(element.children, inheritedNode: element, pieces: &pieces,
                                      lostPicture: &lostPicture, combinesUpright: combinesUpright,
                                      imageLoader: imageLoader)
            }
        }
    }

    @inline(never)
    private static func appendRubyAnnotationText(
        _ raw: String,
        of node: ComputedStyleNode,
        combinesUpright: Bool,
        to pieces: inout [RubyAnnotationPiece]
    ) {
        let style = node.style
        let text = InlineLayout.collapseText(raw, mode: style.whiteSpace)
        guard !text.isEmpty else { return }
        let segments = combinesUpright && !text.allSatisfy(\.isWhitespace)
            ? style.textCombineUpright.segments(of: text) : [(text: text, combined: false)]
        for segment in segments {
            var piece = RubyAnnotationPiece(
                text: segment.combined ? "\u{FFFC}" : segment.text, style: style,
                nodeID: node.nodeID, linkTarget: node.linkTarget)
            if segment.combined {
                piece.combined = CombinedUprightUnit(
                    text: segment.text, style: style, sourceRange: NSRange(location: 0, length: 0),
                    nodeID: node.nodeID, linkTarget: node.linkTarget)
            }
            pieces.append(piece)
        }
    }

    /// A picture that does not load leaves nothing in the reading.
    @inline(never)
    private static func appendRubyAnnotationPicture(
        _ element: ComputedStyleNode,
        imageLoader: (String) -> PlatformImage?,
        to pieces: inout [RubyAnnotationPiece],
        lostPicture: inout Bool
    ) {
        let src = element.semanticElement?.attribute("src") ?? ""
        guard let image = imageLoader(src), image.size.width > 0, image.size.height > 0 else {
            lostPicture = true
            return
        }
        var piece = RubyAnnotationPiece(text: "\u{FFFC}", style: element.style,
                                        nodeID: element.nodeID, linkTarget: element.linkTarget)
        piece.atomic = AtomicInline(source: src, image: image, usedSize: image.size,
                                    nodeID: element.nodeID, linkTarget: element.linkTarget)
        pieces.append(piece)
    }

    private static func trimRubyAnnotationEdges(
        _ pieces: [RubyAnnotationPiece]
    ) -> [RubyAnnotationPiece] {
        var result = pieces
        while let first = result.first {
            let text = first.text.drop(while: { $0.isWhitespace })
            if text.isEmpty {
                result.removeFirst()
            } else if text.count != first.text.count {
                result[0] = RubyAnnotationPiece(
                    text: String(text),
                    style: first.style,
                    nodeID: first.nodeID,
                    linkTarget: first.linkTarget
                )
                break
            } else {
                break
            }
        }
        while let last = result.last {
            let text = last.text.reversed().drop(while: { $0.isWhitespace }).reversed()
            if text.isEmpty {
                result.removeLast()
            } else if text.count != last.text.count {
                result[result.count - 1] = RubyAnnotationPiece(
                    text: String(text),
                    style: last.style,
                    nodeID: last.nodeID,
                    linkTarget: last.linkTarget
                )
                break
            } else {
                break
            }
        }
        return result
    }

    /// The EPUB cover idiom: `<svg viewBox="0 0 1000 1333" width="100%"
    /// height="100%"><image xlink:href="cover.jpg"/></svg>` — an SVG element
    /// used purely as a wrapper around one raster image. Returns the image
    /// source, or nil when the SVG carries any real vector content.
    ///
    /// This is NOT general SVG support: a single `<image>` and nothing else to
    /// draw. `BrowserLayoutCapabilityScanner` calls the SAME predicate, so the
    /// scanner and the box tree can never disagree about which SVGs are
    /// renderable.
    static func svgWrappedImageSource(_ element: HTMLDOMElementSnapshot) -> String? {
        guard element.tagName == "svg" else { return nil }
        guard case .rasterWrapper(let source) = element.svgRenderability else {
            return nil
        }
        return source
    }

    /// Emits an SVG-wrapped cover image as a replaced element. BoxTreeBuilder
    /// records intrinsic data only; BlockLayout owns its final used size once
    /// the containing block is known.
    private static func appendSVGImageRun(
        _ node: ComputedStyleNode,
        source: String,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder,
        imageLoader: (String) -> PlatformImage?
    ) {
        let range = sourceText.appendPicture()
        guard let image = imageLoader(source) else { return }
        let intrinsic = image.size
        guard intrinsic.width > 0, intrinsic.height > 0 else { return }
        runs.append(InlineRun(
            text: "\u{FFFC}", style: node.style,
            sourceRange: range,
            nodeID: node.nodeID, linkTarget: node.linkTarget,
            atomic: AtomicInline(
                source: source, image: image, usedSize: intrinsic,
                nodeID: node.nodeID, linkTarget: node.linkTarget
            )
        ))
    }

    /// A transparent picture of `size` points, held in a handful of pixels:
    /// what an svg with nothing in it draws. Layout reads a picture's size
    /// from the image itself.
    private static func blankImage(size: CGSize) -> PlatformImage {
        // A few pixels are enough for nothing, but a bitmap is a whole number
        // of them and the picture's proportions are read back from it: 8 across
        // made a 563×751 viewBox 8×11, a picture 15pt too tall in a 366pt
        // column. Take the smallest width whose height is a whole number to
        // within a thousandth (3×4 for that one).
        let ratio = size.height / size.width
        func isWhole(_ width: Int) -> Bool {
            let height: CGFloat = CGFloat(width) * ratio
            guard height >= 0.5 else { return false }
            let error: CGFloat = height.rounded() / height - 1
            return abs(error) < 0.001
        }
        let across: Int = (1...64).first(where: isWhole) ?? 64
        let pixels = CGSize(width: CGFloat(across), height: max(1, (CGFloat(across) * ratio).rounded()))
        let bitmap = PlatformGraphics.image(size: pixels, scale: 1, opaque: false) {}
        return PlatformGraphics.image(bitmap, scale: pixels.width / size.width)
    }

    /// An `<svg>` with nothing to draw (`SVGRenderability.empty`) is the
    /// replaced element it would be with a picture in it: a blank picture of
    /// the viewBox's size — 300×150, the default object size, without one —
    /// that BlockLayout sizes like the cover idiom above. It takes its one
    /// character of the source text, as every picture does.
    private static func appendEmptySVGRun(
        _ node: ComputedStyleNode,
        element: HTMLDOMElementSnapshot,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder
    ) {
        let range = sourceText.appendPicture()
        let box = (element.attribute("viewBox") ?? element.attribute("viewbox") ?? "")
            .split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        let intrinsic = box.count == 4 && box[2] > 0 && box[3] > 0
            ? CGSize(width: box[2], height: box[3]) : CGSize(width: 300, height: 150)
        runs.append(InlineRun(
            text: "\u{FFFC}", style: node.style,
            sourceRange: range,
            nodeID: node.nodeID, linkTarget: node.linkTarget,
            atomic: AtomicInline(
                source: "", image: blankImage(size: intrinsic), usedSize: intrinsic,
                nodeID: node.nodeID, linkTarget: node.linkTarget
            )
        ))
    }

    private static func appendImageRun(
        _ node: ComputedStyleNode,
        to runs: inout [InlineRun],
        sourceText: inout SourceTextBuilder,
        imageLoader: (String) -> PlatformImage?
    ) {
        let range = sourceText.pictureRange(for: node)
        let src = node.semanticElement?.attribute("src") ?? ""
        let image = imageLoader(src)
        let intrinsic = image?.size ?? .zero
        guard intrinsic.width > 0, intrinsic.height > 0, let image else {
            if src.hasPrefix(BrowserExternalRenderRequest.sourcePrefix) {
                runs.append(undrawnPictureMark(node, after: range))
            }
            return
        }
        runs.append(InlineRun(
            text: "\u{FFFC}", style: node.style,
            sourceRange: range,
            nodeID: node.nodeID, linkTarget: node.linkTarget,
            atomic: AtomicInline(
                source: src, image: image, usedSize: intrinsic,
                nodeID: node.nodeID, linkTarget: node.linkTarget
            )
        ))
    }

    private static func makeBlockImage(
        for node: ComputedStyleNode,
        imageLoader: (String) -> PlatformImage?
    ) -> AtomicInline? {
        let src = node.semanticElement?.attribute("src") ?? ""
        guard let image = imageLoader(src) else { return nil }
        return AtomicInline(
            source: src, image: image, usedSize: image.size,
            nodeID: node.nodeID, linkTarget: node.linkTarget
        )
    }

    // MARK: - Group lifecycle

    /// Closes the pending inline group as an anonymous block at the CURRENT
    /// position in the sibling order (a block sibling is about to follow).
    private static func flushGroup(
        _ runs: inout [InlineRun],
        style: ComputedStyle,
        into kids: inout [BlockBox],
        assignedFirstInlineContext: inout Bool
    ) {
        let visible = visibleRuns(runs)
        guard !visible.isEmpty else {
            runs = []
            return
        }
        kids.append(BlockBox(
            style: anonymousBlockStyle(inheriting: style),
            boxType: .anonymous,
            inlineRuns: visible,
            ownsFirstFormattedLine: !assignedFirstInlineContext
        ))
        assignedFirstInlineContext = true
        runs = []
    }

    /// Anonymous boxes inherit only the inheritable properties (CSS 2.1
    /// §9.2.1.1). Passing the parent style through verbatim leaks `float`,
    /// margins and sizing into the wrapper: a leaked float turns it into an
    /// occlusion that shoves following siblings' line bands below itself.
    static func anonymousBlockStyle(inheriting style: ComputedStyle) -> ComputedStyle {
        var style = style
        style.display = .block
        // Not inherited: a list item's anonymous boxes are not list items, and
        // an inline-table's anonymous row is no inline-table.
        style.isListItem = false
        style.isInlineTable = false
        style.cssFloat = .none
        style.cssClear = .none
        // An anonymous box is in the flow of the box it wraps: the place and
        // the box model are that box's alone.
        style.position = .static
        style.insetTop = nil; style.insetRight = nil
        style.insetBottom = nil; style.insetLeft = nil
        style.zIndex = nil
        style.boxSizingBorderBox = false
        style.marginTop = .px(0); style.marginRight = .px(0)
        style.marginBottom = .px(0); style.marginLeft = .px(0)
        style.paddingTop = .px(0); style.paddingRight = .px(0)
        style.paddingBottom = .px(0); style.paddingLeft = .px(0)
        style.width = .auto; style.height = .auto
        style.minWidth = nil; style.maxWidth = nil
        style.minHeight = nil; style.maxHeight = nil
        style.borderTopWidth = 0; style.borderRightWidth = 0
        style.borderBottomWidth = 0; style.borderLeftWidth = 0
        style.pendingBorderTopWidth = nil; style.pendingBorderRightWidth = nil
        style.pendingBorderBottomWidth = nil; style.pendingBorderLeftWidth = nil
        style.borderTopStyle = .solid; style.borderRightStyle = .solid
        style.borderBottomStyle = .solid; style.borderLeftStyle = .solid
        style.borderTopColor = nil; style.borderRightColor = nil
        style.borderBottomColor = nil; style.borderLeftColor = nil
        style.borderRadius = 0; style.pendingBorderRadius = nil
        style.backgroundColor = nil; style.backgroundImage = nil
        // The parent's rotation already turns this box with it; keeping the
        // declaration would rotate the wrapper a second time about its own center.
        style.transformRotate = nil
        // A page break goes before or after the box that asked for it: a second box made in it
        // (the words after a 對話氣泡 split off its paragraph) broke the page again.
        style.breaksPageBefore = false
        style.breaksPageAfter = false
        return style
    }

    /// Where a picture the host draws stands when it was not drawn: nothing is shaped or
    /// drawn, but the group has content, so the collapsible space after it stays in the
    /// source text as it does after a drawn picture, and whether the host drew it moves no
    /// offset after it. `visibleRuns` takes it out. Generated text is never empty
    /// otherwise.
    private static func undrawnPictureMark(_ node: ComputedStyleNode, after range: NSRange) -> InlineRun {
        generatedTextRun("", node: node, at: NSMaxRange(range))
    }

    private static func isUndrawnPictureMark(_ run: InlineRun) -> Bool {
        run.isGeneratedText && run.text.isEmpty && run.atomic == nil
    }

    private static func visibleRuns(_ runs: [InlineRun]) -> [InlineRun] {
        var visible = runs.contains(where: isUndrawnPictureMark) ? runs.filter { !isUndrawnPictureMark($0) } : runs
        while let last = visible.last,
              last.atomic == nil,
              !last.isHardBreak,
              last.text.allSatisfy({ $0 == " " || $0 == "\t" }) {
            visible.removeLast()
        }
        return visible
    }

    #if DEBUG
    /// BoxTreeBuilder owns unformatted runs only. A non-empty line array here
    /// means shaping escaped the InlineLayout call owned by BlockLayout.
    private static func assertUnformatted(_ box: BlockBox) {
        assert(box.lines.isEmpty, "BoxTreeBuilder must not create LayoutLine values")
        for child in box.children + box.inlineBlockBoxes {
            assertUnformatted(child)
        }
    }
    #endif
}

extension BoxTreeBuilder {
    /// Total block-box count in a tree (lifecycle accounting).
    static func countBoxes(in box: BlockBox) -> Int {
        var count = 1
        for child in box.children + box.inlineBlockBoxes {
            count += countBoxes(in: child)
        }
        return count
    }

    /// Copies DOM identity (tag/class/id/nodeID) onto a box for diagnostics.
    /// Layout never reads these.
    static func attachDebugIdentity(_ box: BlockBox, node: ComputedStyleNode) {
        box.debugTag = node.tag
        box.debugNodeID = node.nodeID
        box.debugID = node.anchorID
        if let element = node.semanticElement {
            box.debugClasses = element.classTokens
        }
    }
}
