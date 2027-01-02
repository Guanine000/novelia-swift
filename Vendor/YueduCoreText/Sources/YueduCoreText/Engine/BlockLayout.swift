import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// One-pass block formatting: resolves used widths/margins/paddings and stacks
/// children along the BLOCK axis. `containerWidth` is the parent's *content*
/// width (physical). Phase 3A: the stacking algorithm operates on logical
/// coordinates — children advance along block-start → block-end and are
/// positioned at inline-start — with the physical direction decided by the
/// writing mode. For horizontalTB this is byte-for-byte the historical
/// top-to-bottom stacking; for verticalRL it becomes right-to-left.
enum BlockLayout {

    /// Lays out `box` and all descendants; returns the box's content-box extent
    /// along the BLOCK axis. `rootFontSize` is the chapter's root font size —
    /// the rem base (never the current element's font size).
    ///
    /// Child frames are positioned relative to THIS box's CONTENT box (inside
    /// border+padding). The fragment walk adds each box's own border+padding
    /// when descending, so parent padding is never double-counted.
    @discardableResult
    static func layOut(
        root box: BlockBox,
        containerWidth: CGFloat,
        inlineContainingSize: CGFloat? = nil,
        rootFontSize: CGFloat = 17,
        writingMode: ReaderWritingMode = .horizontal,
        textWritingMode: ReaderWritingMode? = nil,
        floatContext: FloatContext? = nil,
        blockOffsetY: CGFloat = 0,
        inlineOffsetX: CGFloat = 0,
        sourceText: String = "",
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil,
        cjkTypographyStyle: CJKTypographyStyle? = nil,
        fragmentHeight: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil,
        viewport: BrowserViewportLayoutState? = nil
    ) -> CGFloat {
        // Retained as a source-compatible call-site parameter while Phase 4E0
        // callers are migrated. It is deliberately not a geometry input:
        // InlineFormattingContext must use this box's final content width.
        _ = inlineContainingSize
        if box.styleIsTable {
            return TableLayout.layOut(
                table: box,
                containerWidth: containerWidth,
                rootFontSize: rootFontSize,
                textWritingMode: textWritingMode ?? writingMode,
                sourceText: sourceText,
                fontResolver: fontResolver,
                cjkTypographyStyle: cjkTypographyStyle,
                fragmentHeight: fragmentHeight,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth,
                viewport: viewport
            )
        }
        resolveBlockReplacedSize(
            in: box,
            containingInlineSize: containerWidth,
            rootFontSize: rootFontSize,
            textWritingMode: textWritingMode ?? writingMode,
            continuousPictureBlockLimit: fragmentHeight == nil ? pictureBlockLimit(
                fragmentHeight: nil, viewportHeight: viewportHeight,
                textWritingMode: textWritingMode ?? writingMode) : nil,
            viewportHeight: viewportHeight,
            viewportWidth: viewportWidth
        )
        var sides = resolveSides(box, containerWidth: containerWidth, rootFontSize: rootFontSize, writingMode: writingMode,
                                 viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        // Paged replaced-element fit policy is resolved before float exclusion
        // and line breaking. Doing this later in PageWalker would shrink only
        // the painted image while surrounding text still excluded the original
        // 300pt-tall rectangle.
        if box.isFloated,
           let pageHeight = fragmentHeight,
           let attachment = box.imageAttachment {
            let availableHeight = max(
                1,
                pageHeight - sides.margins.vertical - sides.padding.vertical - sides.borders.vertical
            )
            if attachment.usedSize.height > availableHeight {
                let scale = availableHeight / attachment.usedSize.height
                box.imageAttachment = AtomicInline(
                    source: attachment.source,
                    image: attachment.image,
                    usedSize: CGSize(
                        width: max(1, attachment.usedSize.width * scale),
                        height: availableHeight
                    ),
                    nodeID: attachment.nodeID,
                    linkTarget: attachment.linkTarget
                )
                sides = resolveSides(
                    box,
                    containerWidth: containerWidth,
                    rootFontSize: rootFontSize,
                    writingMode: writingMode,
                    viewportHeight: viewportHeight,
                    viewportWidth: viewportWidth
                )
            }
        }
        box.margins = sides.margins
        box.padding = sides.padding
        box.borders = sides.borders
        box.contentSize.width = sides.contentWidth
        // Frame is physical; its width is the inline-axis extent of the box.
        box.frame = ParentLocalRect(rawValue: CGRect(x: 0, y: 0, width: sides.borderBoxWidth, height: 0))

        // Create or inherit FloatContext (only for horizontal writing mode in Phase 4B).
        // An inherited context keeps the creating box's x axis; a context born
        // here starts a fresh axis at this box's content origin.
        let fc: FloatContext?
        let fcInlineOffsetX: CGFloat
        if writingMode == .horizontal {
            if let inherited = floatContext {
                fc = inherited
                fcInlineOffsetX = inlineOffsetX
            } else {
                fc = FloatContext(containerWidth: sides.contentWidth)
                fcInlineOffsetX = 0
            }
        } else {
            fc = nil
            fcInlineOffsetX = 0
        }
        if box.styleIsListItem {
            // Every float placed so far precedes this item; the ones placed
            // while laying out its content are its own and leave its marker be.
            box.floatsBeforeListItem = (fc?.activeFloats ?? [],
                                        fcInlineOffsetX ..< fcInlineOffsetX + sides.contentWidth)
        }

        var cursorBlock: CGFloat = 0   // content-box-relative, along block axis
        var previousBlockEndMargin: CGFloat? = nil
        var hasInFlowChild = false

        // A flex container's children are its items: `FlexLayout` sizes and
        // places them, and only the ones out of the flow are left to the loop.
        // (All of it is in functions of their own: every local and argument
        // here is paid for by each level of nesting, flex or not.)
        layOutFlexItems(
            of: box, writingMode: writingMode, into: &cursorBlock,
            rootFontSize: rootFontSize, textWritingMode: textWritingMode, sourceText: sourceText,
            fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
            fragmentHeight: fragmentHeight, viewportHeight: viewportHeight, viewportWidth: viewportWidth,
            viewport: viewport)

        for child in box.children {
            // A caller that will discard this tree stops here (see `LayoutAbandonment`).
            if Task.isCancelled, LayoutAbandonment.whenCancelled { break }
            if isLaidOutFlexItem(child, of: box, writingMode: writingMode) { continue }
            if child.isAbsolutelyPositioned, writingMode == .horizontal {
                layOutAbsolutelyPositioned(
                    child, in: box, rootFontSize: rootFontSize, textWritingMode: textWritingMode,
                    sourceText: sourceText, fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight, viewportHeight: viewportHeight, viewportWidth: viewportWidth,
                    viewport: viewport)
                continue
            }
            // Resolve the child's used box model before positioning it. Reading
            // `child.margins` before the recursive layout left every fresh box
            // at zero, so fixed-width blocks with auto margins were pinned left.
            resolveBlockReplacedSize(
                in: child,
                containingInlineSize: box.contentSize.width,
                rootFontSize: rootFontSize,
                textWritingMode: textWritingMode ?? writingMode,
                continuousPictureBlockLimit: fragmentHeight == nil ? pictureBlockLimit(
                    fragmentHeight: nil, viewportHeight: viewportHeight,
                    textWritingMode: textWritingMode ?? writingMode) : nil,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth,
                containingBlock: box
            )
            let childSides = resolveSides(
                child,
                containerWidth: box.contentSize.width,
                rootFontSize: rootFontSize,
                writingMode: writingMode,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth
            )
            child.margins = childSides.margins
            child.padding = childSides.padding
            child.borders = childSides.borders
            child.contentSize.width = childSides.contentWidth

            // 1. Clearance calculation
            if let fc = fc, child.styleClear != .none {
                let clearedY = fc.clearance(for: child.styleClear, currentY: blockOffsetY + cursorBlock)
                if clearedY > blockOffsetY + cursorBlock {
                    cursorBlock = clearedY - blockOffsetY
                    // CSS 2.1 §8.3.1: clearance prevents margins from collapsing with preceding siblings
                    previousBlockEndMargin = nil
                }
            }

            if child.isFloated, writingMode == .horizontal, let fc = fc {
                // 2. Floated Child
                // A float establishes its own formatting context. Its contents
                // are local to the float and must not wrap around the parent
                // context's floats before the outer float has even been placed.
                let childContentHeight = layOut(
                    root: child,
                    containerWidth: box.contentSize.width,
                    rootFontSize: rootFontSize,
                    writingMode: writingMode,
                    textWritingMode: textWritingMode,
                    floatContext: nil,
                    blockOffsetY: 0,
                    sourceText: sourceText,
                    fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                )

                let borderBoxBlockExtent = child.borders.vertical + child.padding.vertical + childContentHeight
                let borderBoxInlineExtent = child.borderBoxWidth

                let marginBoxSize = CGSize(
                    width: borderBoxInlineExtent + child.margins.horizontal,
                    height: borderBoxBlockExtent + child.margins.vertical
                )

                let placed = fc.placeFloat(
                    side: child.styleFloat,
                    marginBoxSize: marginBoxSize,
                    margins: child.margins,
                    startY: blockOffsetY + cursorBlock,
                    inlineRange: fcInlineOffsetX ..< (fcInlineOffsetX + box.contentSize.width),
                    nodeID: child.debugNodeID,
                    clear: child.styleClear
                )

                let childLocalX = placed.borderBox.minX
                let childLocalY = placed.borderBox.minY - blockOffsetY

                child.logicalInlineOrigin = childLocalX
                child.logicalBlockOrigin = childLocalY
                child.frame = ParentLocalRect(rawValue: CGRect(
                    x: childLocalX,
                    y: childLocalY,
                    width: borderBoxInlineExtent,
                    height: borderBoxBlockExtent
                ))

                // Floats do not collapse margins with normal-flow siblings
                previousBlockEndMargin = nil
            } else {
                // 3. Normal Flow Child
                let childMarginBlockStart = LogicalGeometry.blockStart(edge: child.margins, mode: writingMode)
                let childMarginBlockEnd = LogicalGeometry.blockEnd(edge: child.margins, mode: writingMode)
                let childMarginInlineStart = LogicalGeometry.inlineStart(edge: child.margins, mode: writingMode)
                let collapsedTop: CGFloat
                var marginFoldedIntoParent = false
                var marginCollapseBase: CGFloat?

                if let prev = previousBlockEndMargin {
                    collapsedTop = Margins.collapse(prev, childMarginBlockStart)
                    child.logicalBlockOrigin = cursorBlock - prev + collapsedTop
                    marginCollapseBase = prev
                } else if !hasInFlowChild
                            && cursorBlock == 0
                            && child.styleClear == .none
                            && !establishesBlockFormattingContext(box)
                            && LogicalGeometry.blockStart(edge: box.borders, mode: writingMode) == 0
                            && LogicalGeometry.blockStart(edge: box.padding, mode: writingMode) == 0 {
                    collapsedTop = childMarginBlockStart
                    child.logicalBlockOrigin = 0
                    LogicalGeometry.setBlockStart(
                        Margins.collapse(LogicalGeometry.blockStart(edge: box.margins, mode: writingMode), collapsedTop),
                        of: &box.margins, mode: writingMode)
                    marginFoldedIntoParent = true
                } else {
                    collapsedTop = childMarginBlockStart
                    child.logicalBlockOrigin = cursorBlock + childMarginBlockStart
                }

                if child.styleClear != .none, let fc = fc {
                    let clearanceY = fc.clearance(for: child.styleClear, currentY: blockOffsetY + child.logicalBlockOrigin)
                    if clearanceY > blockOffsetY + child.logicalBlockOrigin {
                        child.logicalBlockOrigin = clearanceY - blockOffsetY
                        previousBlockEndMargin = nil
                    }
                }
                child.logicalInlineOrigin = childMarginInlineStart

                let childBlockOffsetY = blockOffsetY + child.logicalBlockOrigin
                    + LogicalGeometry.blockStart(edge: child.borders, mode: writingMode)
                    + LogicalGeometry.blockStart(edge: child.padding, mode: writingMode)

                let childContentHeight = layOut(
                    root: child,
                    containerWidth: box.contentSize.width,
                    rootFontSize: rootFontSize,
                    writingMode: writingMode,
                    textWritingMode: textWritingMode,
                    floatContext: fc,
                    blockOffsetY: childBlockOffsetY,
                    inlineOffsetX: fcInlineOffsetX + child.logicalInlineOrigin
                        + LogicalGeometry.inlineStart(edge: child.borders, mode: writingMode)
                        + LogicalGeometry.inlineStart(edge: child.padding, mode: writingMode),
                    sourceText: sourceText,
                    fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                )

                // A first-child fold inside the child's own layout grows its
                // block-start margin only after this level consumed it; the
                // grown margin must be re-accounted the way it was consumed or
                // fold chains through margin-less ancestors drop it (CSS 2.1 §8.3.1).
                let grownMarginBlockStart = LogicalGeometry.blockStart(edge: child.margins, mode: writingMode)
                if grownMarginBlockStart != childMarginBlockStart {
                    if marginFoldedIntoParent {
                        // The parent's margin already holds the child's former
                        // one, so collapse with the grown margin's own share.
                        LogicalGeometry.setBlockStart(
                            Margins.collapse(LogicalGeometry.blockStart(edge: box.margins, mode: writingMode),
                                             grownMarginBlockStart),
                            of: &box.margins, mode: writingMode)
                    } else if let base = marginCollapseBase {
                        child.logicalBlockOrigin +=
                            Margins.collapse(base, grownMarginBlockStart)
                            - Margins.collapse(base, childMarginBlockStart)
                    } else {
                        child.logicalBlockOrigin += grownMarginBlockStart - childMarginBlockStart
                    }
                }

                let borderBoxBlockExtent = LogicalGeometry.blockAxisExtent(child.borders, mode: writingMode)
                    + LogicalGeometry.blockAxisExtent(child.padding, mode: writingMode)
                    + childContentHeight

                let inlineExtent = child.borderBoxWidth
                switch writingMode {
                case .horizontal:
                    child.frame = ParentLocalRect(rawValue: CGRect(
                        x: child.logicalInlineOrigin,
                        y: child.logicalBlockOrigin,
                        width: inlineExtent,
                        height: borderBoxBlockExtent
                    ))
                case .verticalRTL:
                    let parentContentBlockExtent = box.contentSize.width
                    let blockPosFromRight = child.logicalBlockOrigin
                    let x = parentContentBlockExtent - blockPosFromRight - borderBoxBlockExtent
                    child.frame = ParentLocalRect(rawValue: CGRect(
                        x: x,
                        y: child.logicalInlineOrigin,
                        width: borderBoxBlockExtent,
                        height: inlineExtent
                    ))
                }
                // Likewise its last child's block-end margin may have left
                // through the child's end and joined the child's own.
                let grownMarginBlockEnd = LogicalGeometry.blockEnd(edge: child.margins, mode: writingMode)
                if borderBoxBlockExtent == 0, isSelfCollapsing(child) {
                    // CSS 2.1 §8.3.1: a box with nothing in it and no height
                    // has adjoining block-start and block-end margins. They
                    // are one margin, which joins whatever margin it meets on
                    // either side. Stacked instead, an empty `<h1>` above a
                    // cover pushed it down by both margins (45.6 for
                    // WebKit's 22.8).
                    if marginFoldedIntoParent {
                        // Still nothing in flow before the next child, whose
                        // margin leaves through this box's start as well.
                        LogicalGeometry.setBlockStart(
                            Margins.collapse(LogicalGeometry.blockStart(edge: box.margins, mode: writingMode),
                                             grownMarginBlockEnd),
                            of: &box.margins, mode: writingMode)
                    } else {
                        let before = previousBlockEndMargin ?? 0
                        let joined = Margins.collapse(
                            before, Margins.collapse(grownMarginBlockStart, grownMarginBlockEnd))
                        cursorBlock = cursorBlock - before + joined
                        previousBlockEndMargin = joined
                        hasInFlowChild = true
                    }
                } else {
                    cursorBlock = child.logicalBlockOrigin + borderBoxBlockExtent + grownMarginBlockEnd
                    previousBlockEndMargin = grownMarginBlockEnd
                    hasInFlowChild = true
                }
            }
        }

        if !box.inlineRuns.isEmpty {
            // An inline-block is sized and laid out before its line is shaped:
            // the line breaker reserves its margin box, and it sits on the
            // baseline of its own last line. Its contents form their own
            // formatting context, so no float of this one reaches inside.
            // Always complete, as viewport layout demands lines only of boxes
            // in the block flow; the walker reaches these through their line.
            // Scroll mode lays them out only when this box's lines are shaped.
            let containingWidth = box.contentSize.width
            let layOutInlineBlocks = {
                for unit in box.inlineBlockBoxes {
                    layOut(
                        root: unit,
                        containerWidth: containingWidth,
                        rootFontSize: rootFontSize,
                        writingMode: writingMode,
                        textWritingMode: textWritingMode,
                        floatContext: nil,
                        sourceText: sourceText,
                        fontResolver: fontResolver,
                        cjkTypographyStyle: cjkTypographyStyle,
                        fragmentHeight: fragmentHeight,
                        viewportHeight: viewportHeight, viewportWidth: viewportWidth
                    )
                }
            }
            // Replaced used values and line breaking share the same final
            // containing-block content width. BoxTreeBuilder may carry a
            // provisional size for intrinsic discovery, but it is never the
            // authoritative used value.
            box.inlineRuns = resolveInlineReplacedSizes(
                box.inlineRuns,
                in: box,
                containingInlineSize: box.contentSize.width,
                rootFontSize: rootFontSize,
                textWritingMode: textWritingMode ?? writingMode,
                fragmentHeight: fragmentHeight,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth
            )
            let inlineFormattingSize = box.contentSize.width
            // FloatContext retains every placed float for sibling clearance.
            // Once all of them end above this inline context, the legacy
            // pipeline kept the recursively established inline size and never
            // entered float reflow. Do the same before InlineLayout chooses its
            // no-exclusion fast path; stale floats must not narrow later boxes
            // to FloatContext.containerWidth merely by remaining recorded.
            let relevantFloatContext = fc.flatMap { context in
                context.activeFloats.contains { $0.bottom > blockOffsetY }
                    ? context
                    : nil
            }
            let firstLineConstraint: InlineFirstLineConstraint
            if box.ownsFirstFormattedLine, writingMode == .horizontal {
                switch box.styleTextIndent {
                case .length(let length):
                    let usedTextIndent = CSSLengthResolver.resolve(
                        length,
                        emBase: box.styleFontSize,
                        remBase: rootFontSize,
                        percentBase: inlineFormattingSize
                    ) ?? 0
                    firstLineConstraint = InlineFirstLineConstraint(
                        textIndent: usedTextIndent,
                        rightToLeft: box.styleIsRightToLeft
                    )
                case .unsupported:
                    // A value outside the subset (`CSSTextIndent.declaration`) indents
                    // nothing: admission reports the chapter as laid out with less than
                    // its CSS asks (`UnsupportedFeature.textIndent`), never refused.
                    firstLineConstraint = .none
                }
            } else {
                firstLineConstraint = .none
            }
            let context = InlineFormattingContext(
                containingInlineSize: inlineFormattingSize,
                rootFontSize: rootFontSize,
                lineHeight: box.styleLineHeight,
                writingMode: textWritingMode ?? writingMode,
                sourceText: sourceText,
                fontResolver: fontResolver,
                floatContext: relevantFloatContext,
                blockOffsetY: blockOffsetY,
                inlineOffsetX: fcInlineOffsetX,
                firstLineConstraint: firstLineConstraint,
                paragraphStyle: box.style,
                fontCache: viewport?.fontCache,
                cjkTypographyStyle: cjkTypographyStyle,
                listMarkers: box.listMarkers
            )
            if let viewport {
                box.lines = viewport.lines(for: box, context: context, prepareRuns: layOutInlineBlocks)
            } else {
                layOutInlineBlocks()
                box.lines = InlineLayout.layoutLines(runs: box.inlineRuns, context: context)
            }
        }
        #if DEBUG
        assert(viewport != nil || box.inlineRuns.isEmpty || !box.lines.isEmpty)
        #endif

        // The last child's block-end margin leaves through an end with no
        // border or padding, of a box whose height is auto, and joins the box's
        // own block-end margin (CSS 2.1 §8.3.1): `<div><p>…</p></div>` followed
        // by a margin-less block keeps the paragraph's 1em between them
        // (measured, WebKit iOS 27.2). A box that establishes a block
        // formatting context keeps it inside.
        if box.lines.isEmpty, !establishesBlockFormattingContext(box), let last = previousBlockEndMargin,
           LogicalGeometry.blockEnd(edge: box.borders, mode: writingMode) == 0,
           LogicalGeometry.blockEnd(edge: box.padding, mode: writingMode) == 0,
           box.styleHeight.isAutoForMarginCollapsing {
            cursorBlock -= last
            LogicalGeometry.setBlockEnd(
                Margins.collapse(LogicalGeometry.blockEnd(edge: box.margins, mode: writingMode), last),
                of: &box.margins, mode: writingMode)
        }

        // An empty list item holds the one line its marker sits on
        // (`ListMarker.ownLine`; none when it draws no marker). An item whose
        // content starts with a table or a block image gets no extra line.
        if let marker = box.unanchoredListMarker, box.inlineRuns.isEmpty,
           !box.children.contains(where: { !$0.isOutOfFlow }) {
            cursorBlock = max(cursorBlock, marker.ownLine.above + marker.ownLine.below)
        }

        var minLineTop: CGFloat = 0
        for line in box.lines {
            cursorBlock = max(cursorBlock, line.top + line.height)
            minLineTop = min(minLineTop, line.top)
        }
        if minLineTop < 0 { cursorBlock -= minLineTop }
        if let viewport, !box.inlineRuns.isEmpty {
            cursorBlock = max(cursorBlock, viewport.height(for: box))
        }
        if !box.lines.isEmpty || (viewport != nil && !box.inlineRuns.isEmpty) {
            cursorBlock += box.styleParagraphSpacing
        }

        // Block-level replaced element (image): its content box IS the image.
        if let attachment = box.imageAttachment {
            box.contentSize = attachment.usedSize
            switch writingMode {
            case .horizontal: cursorBlock = attachment.usedSize.height
            case .verticalRTL: cursorBlock = attachment.usedSize.width
            }
        }

        var totalHeight = cursorBlock
        if floatContext == nil, let fc = fc {
            totalHeight = max(totalHeight, fc.maxBottom)
        }

        box.contentSize.height = max(0, totalHeight)
        // `box-sizing: border-box`: a declared height measures the border box.
        let blockBoxExtras: CGFloat = box.styleBoxSizingBorderBox && box.imageAttachment == nil
            ? LogicalGeometry.blockAxisExtent(box.borders, mode: writingMode)
                + LogicalGeometry.blockAxisExtent(box.padding, mode: writingMode)
            : 0
        // Percentage heights stay auto: normal-flow layout has no definite
        // containing-block height to resolve them against. A horizontal block picture's
        // height is the one `resolveReplacedSize` gave it, its clamps applied.
        if box.isHorizontalReplacedBlock(writingMode) {
        } else if box.styleHeight.containsPercentage {
        } else if let used = CSSLengthResolver.resolve(
            box.styleHeight,
            emBase: box.styleFontSize,
            remBase: rootFontSize,
            percentBase: 0,
            viewportHeight: viewportHeight,
            viewportWidth: viewportWidth
        ) {
            box.contentSize.height = max(0, used - blockBoxExtras)
        }
        // The maximum, then the minimum over it (CSS 2.1 §10.7). A picture's are its used size's.
        // Not the root's (`<body>`'s): its content runs on past it in WebKit too, and the
        // document's extent, which pages and scrolling read from the root, takes it all in.
        box.heightHeldByMaximum = false
        if box.imageAttachment == nil, box.parentBox != nil,
           let maximum = usedMaximumHeight(of: box, rootFontSize: rootFontSize,
                                           viewportHeight: viewportHeight, viewportWidth: viewportWidth) {
            let held = max(0, maximum - blockBoxExtras)
            box.heightHeldByMaximum = held < box.contentSize.height - 0.001
            box.contentSize.height = min(box.contentSize.height, held)
        }
        if let minimum = usedMinimumHeight(of: box, rootFontSize: rootFontSize, writingMode: writingMode,
                                           textWritingMode: textWritingMode,
                                           viewportHeight: viewportHeight, viewportWidth: viewportWidth) {
            box.contentSize.height = max(box.contentSize.height, minimum - blockBoxExtras)
        }
        if writingMode == .horizontal {
            placeBottomPinned(in: box, rootFontSize: rootFontSize,
                              viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        }
        box.frame = ParentLocalRect(rawValue: CGRect(
            x: box.frame.rawValue.minX,
            y: box.frame.rawValue.minY,
            width: box.frame.rawValue.width,
            height: LogicalGeometry.blockAxisExtent(box.borders, mode: writingMode)
                + LogicalGeometry.blockAxisExtent(box.padding, mode: writingMode)
                + box.contentSize.height
        ))
        recordOverflow(of: box, contentHeight: totalHeight, writingMode: writingMode)
        return box.contentSize.height
    }

    /// Records where `box`'s content runs past its border box (`BlockBox.overflowBlockEnd`):
    /// its own content, `contentHeight` tall, or a child's that runs past it. Absolutely
    /// positioned children are out of the flow pagination walks.
    @inline(never)
    static func recordOverflow(of box: BlockBox, contentHeight: CGFloat, writingMode: ReaderWritingMode) {
        let opening = LogicalGeometry.blockStart(edge: box.borders, mode: writingMode)
            + LogicalGeometry.blockStart(edge: box.padding, mode: writingMode)
        var end = opening + contentHeight
        box.holdsOverflow = end > box.frame.rawValue.height + 0.5
        for child in box.children where !child.isAbsolutelyPositioned {
            if let childEnd = child.overflowBlockEnd {
                end = max(end, opening + child.frame.rawValue.minY + childEnd)
            }
        }
        box.overflowBlockEnd = end > box.frame.rawValue.height + 0.5 ? end : nil
    }

    /// Resolves the used size of a replaced element against the containing block.
    /// Preserves aspect ratio when exactly one dimension is specified; clamps to
    /// `max-width`; `max-width: 100%` (the common EPUB rule) clamps to the container.
    /// In horizontal writing, a clamp to `max-width` or `max-height` scales the other
    /// dimension only when that one is auto (CSS 2.1 §10.4): a height from CSS stays when
    /// the width is clamped, and `object-fit` decides how the picture fills the box. A
    /// height from an HTML attribute scales with the width, as the reader's defaults
    /// (`img { height: auto }`) have it; so does every height in vertical writing.
    /// `containerHeight` is the containing block's height when it is definite
    /// (`definiteContentHeight`), what a percentage height or maximum height resolves
    /// against.
    static func resolveReplacedSize(
        intrinsic: CGSize,
        style: ComputedStyle,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        containerHeight: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil,
        textWritingMode: ReaderWritingMode = .horizontal
    ) -> CGSize {
        let ctx = LayoutContext(
            rootFontSize: rootFontSize, percentBase: containerWidth,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth
        )
        let widthSpec = resolve(style.width, style: style, ctx: ctx)
        let heightSpec = replacedBlockLength(style.height, style: style, rootFontSize: rootFontSize,
                                             containerHeight: containerHeight,
                                             viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        // The reader keeps a picture within the container's width: its defaults are
        // `img { max-width: 100% }`, and the container's width is that maximum, applied
        // with the author's in one clamp before the height's.
        let authorMaxWidth = style.maxWidth.flatMap { resolve($0, style: style, ctx: ctx) }
        let maxWidth: CGFloat? = containerWidth > 0 ? min(authorMaxWidth ?? containerWidth, containerWidth)
            : authorMaxWidth
        let maxHeight = style.maxHeight.flatMap {
            replacedBlockLength($0, style: style, rootFontSize: rootFontSize, containerHeight: containerHeight,
                                viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        }

        var w: CGFloat
        var h: CGFloat
        switch (widthSpec, heightSpec) {
        case (.some(let ww), .some(let hh)):
            w = max(ww, 0)
            h = max(hh, 0)
        case (.some(let ww), nil):
            w = max(ww, 0)
            h = intrinsic.height > 0 ? w * intrinsic.height / intrinsic.width : 0
        case (nil, .some(let hh)):
            h = max(hh, 0)
            w = intrinsic.width > 0 ? h * intrinsic.width / intrinsic.height : 0
        default:
            w = intrinsic.width
            h = intrinsic.height
        }
        let horizontal = textWritingMode == .horizontal
        let keepsHeight = horizontal && heightSpec != nil && !style.heightIsPresentational
        let keepsWidth = horizontal && widthSpec != nil
        func clampWidth() {
            guard let maxW = maxWidth, w > maxW else { return }
            let scale = maxW / w
            w = maxW
            if !keepsHeight { h *= scale }
        }
        func clampHeight() {
            guard let maxH = maxHeight, h > maxH else { return }
            let scale = maxH / h
            h = maxH
            if !keepsWidth { w *= scale }
        }
        // The specified dimension is settled first and the auto one follows from it, as
        // WebKit's `computeReplacedLogicalWidth` takes the height as clamped: a kept
        // height's maximum applies before the width's.
        if keepsHeight && !keepsWidth {
            clampHeight()
            clampWidth()
        } else {
            clampWidth()
            clampHeight()
        }
        return CGSize(width: max(w, 0), height: max(h, 0))
    }

    /// A picture's height or maximum height: a percentage, alone or in `calc()`, resolves
    /// against the containing block's height when it is definite and leaves the property
    /// auto otherwise (CSS 2.1 §10.5). Clamped as every resolved length is.
    private static func replacedBlockLength(
        _ length: CSSLength, style: ComputedStyle, rootFontSize: CGFloat, containerHeight: CGFloat?,
        viewportHeight: CGFloat?, viewportWidth: CGFloat?
    ) -> CGFloat? {
        let hasPercentage: Bool
        switch length {
        case .percent: hasPercentage = true
        case .calc(let sum): hasPercentage = sum.percent != 0
        default: hasPercentage = false
        }
        if hasPercentage && containerHeight == nil { return nil }
        return CSSLengthResolver.resolve(length, emBase: style.fontSize, remBase: rootFontSize,
                                         percentBase: containerHeight ?? 0,
                                         viewportHeight: viewportHeight, viewportWidth: viewportWidth)
    }

    /// The block a percentage height inside `box` resolves against: anonymous blocks are
    /// passed over (CSS 2.1 §9.2.1.1), so a picture keeps its containing block when text
    /// beside it splits the content into anonymous boxes.
    private static func percentageHeightBlock(_ box: BlockBox) -> BlockBox {
        var block = box
        while block.boxType == .anonymous, let parent = block.parentBox { block = parent }
        return block
    }

    // MARK: - Sides resolution

    struct Sides {
        var contentWidth: CGFloat
        var borderBoxWidth: CGFloat
        var margins = EdgeSizes.zero
        var padding = EdgeSizes.zero
        var borders = EdgeSizes.zero
    }

    static func resolveSides(
        _ box: BlockBox,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        writingMode: ReaderWritingMode,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil
    ) -> Sides {
        let style = box.style
        let ctx = LayoutContext(rootFontSize: rootFontSize, percentBase: containerWidth,
                                viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        var s = Sides(contentWidth: 0, borderBoxWidth: 0)
        s.padding = EdgeSizes(
            top: resolve(style.paddingTop, style: style, ctx: ctx) ?? 0,
            right: resolve(style.paddingRight, style: style, ctx: ctx) ?? 0,
            bottom: resolve(style.paddingBottom, style: style, ctx: ctx) ?? 0,
            left: resolve(style.paddingLeft, style: style, ctx: ctx) ?? 0
        )
        s.borders = EdgeSizes(top: style.borderTopWidth, right: style.borderRightWidth, bottom: style.borderBottomWidth, left: style.borderLeftWidth)
        s.margins.top = resolve(style.marginTop, style: style, ctx: ctx) ?? 0
        s.margins.bottom = resolve(style.marginBottom, style: style, ctx: ctx) ?? 0

        let ml = resolve(style.marginLeft, style: style, ctx: ctx)
        let mr = resolve(style.marginRight, style: style, ctx: ctx)
        let marginTotalPad = s.padding.horizontal + s.borders.horizontal

        // `box-sizing: border-box`: a declared width, minimum or maximum measures the border
        // box, so the content gets what the padding and borders leave of it.
        let boxExtras = style.boxSizingBorderBox ? marginTotalPad : 0
        let maxWidth = style.maxWidth.flatMap { resolve($0, style: style, ctx: ctx) }.map { max(0, $0 - boxExtras) }
        let fillsAvailableWidth: Bool
        if let attachment = box.imageAttachment {
            s.contentWidth = attachment.usedSize.width
            fillsAvailableWidth = false
        } else {
            switch style.width {
            case .auto:
                let left = ml ?? 0
                let right = mr ?? 0
                let available = max(containerWidth - marginTotalPad - left - right, 0)
                if let preferred = box.shrinkToFitContentWidth {
                    // An inline-block shrinks to fit (CSS 2.1 §10.3.9): its
                    // content's widest line, at most what the line can give it.
                    s.contentWidth = min(preferred, available)
                    fillsAvailableWidth = false
                } else {
                    s.contentWidth = available
                    fillsAvailableWidth = true
                }
            default:
                let width = resolve(style.width, style: style, ctx: ctx).map { $0 - boxExtras } ?? containerWidth
                s.contentWidth = min(max(width, 0), containerWidth)
                fillsAvailableWidth = false
            }
        }

        if let maxWidth {
            s.contentWidth = min(s.contentWidth, max(0, maxWidth))
        }
        // `min-inline-size` (canonical `minWidth`) wins over the maximum, as CSS
        // 2 §10.4 has it. Nothing else sets it, so ordinary EPUBs are untouched.
        let minWidth = style.minWidth.flatMap { resolve($0, style: style, ctx: ctx) }.map { max(0, $0 - boxExtras) }
        if let minWidth, box.imageAttachment == nil {
            s.contentWidth = max(s.contentWidth, minWidth)
        }

        // CSS width:auto consumes the remaining inline space and treats auto
        // margins as zero. Once max-width constrains that width, however, the
        // width equation must be solved again so auto margins receive the new
        // leftover space.
        let maxWidthConstrainedAuto = fillsAvailableWidth
            && maxWidth.map { s.contentWidth <= $0 + 0.001 } != nil
            && s.contentWidth + marginTotalPad + (ml ?? 0) + (mr ?? 0) < containerWidth - 0.001
        // Auto margins are zero on floats and inline-blocks (§10.3.5, §10.3.9).
        if box.isFloated || box.isInlineBlock || (fillsAvailableWidth && !maxWidthConstrainedAuto) {
            s.margins.left = ml ?? 0
            s.margins.right = mr ?? 0
        } else {
            let leftover = containerWidth - s.contentWidth - marginTotalPad - (ml ?? 0) - (mr ?? 0)
            switch (ml, mr) {
            case (.some(let l), .some(let r)):
                // A parent aligned `-webkit-center`/`-webkit-right` (html.css
                // `center`) places the margin box (WebKit
                // `RenderBox::computeInlineDirectionMargins`).
                switch box.parentBox?.style.blockAlignment {
                case .center?:
                    s.margins.left = max(0, leftover / 2) + l
                    s.margins.right = containerWidth - s.contentWidth - marginTotalPad - s.margins.left
                case .right?:
                    s.margins.right = r
                    s.margins.left = containerWidth - s.contentWidth - marginTotalPad - r
                default:
                    // Over-constrained: the end side's margin gives way, the left in a
                    // right-to-left containing block (CSS 2.1 §10.3.3).
                    if box.parentBox?.styleIsRightToLeft == true, !box.isAbsolutelyPositioned {
                        s.margins.right = r
                        s.margins.left = containerWidth - s.contentWidth - marginTotalPad - r
                    } else {
                        s.margins.left = l; s.margins.right = r
                    }
                }
            case (.none, .none):
                s.margins.left = max(leftover / 2, 0); s.margins.right = max(leftover / 2, 0)
            case (.some(let l), .none):
                s.margins.left = l; s.margins.right = max(leftover, 0)
            case (.none, .some(let r)):
                s.margins.left = max(leftover, 0); s.margins.right = r
            }
        }
        s.borderBoxWidth = s.contentWidth + marginTotalPad
        return s
    }

    private static func resolve(_ length: CSSLength, style: ComputedStyle, ctx: LayoutContext) -> CGFloat? {
        CSSLengthResolver.resolve(
            length, emBase: style.fontSize, remBase: ctx.rootFontSize, percentBase: ctx.percentBase,
            viewportHeight: ctx.viewportHeight, viewportWidth: ctx.viewportWidth
        )
    }

    /// A replaced element's intrinsic size in the layout's axes: inline along the line, block
    /// across it. Its style is already in those axes (`LogicalFlow.styleTree`), and an image
    /// in vertical writing stays upright, so its height runs along the column.
    private static func intrinsicSize(of image: PlatformImage, textWritingMode: ReaderWritingMode) -> CGSize {
        LogicalFlow.size(image.size, mode: textWritingMode)
    }

    /// The height of `box`'s content box when it is known before its content is laid
    /// out (CSS 2.1 §10.5): its `height` is a length — not a percentage, which this
    /// engine leaves auto for a block, and not auto. What a picture inside it resolves
    /// a percentage height or maximum height against: a cover page's
    /// `<div style="height: 98vh"><img style="height: 100%"></div>`. Matches the
    /// height `layOut` gives the box once its content is in (its maximum and minimum
    /// height included). In vertical text, the box's width across the page: WKWebView
    /// (iOS 27.2) sets a picture of `width: 50%` in a `width: 200px` block 100 across.
    @inline(never)
    static func definiteContentHeight(
        of box: BlockBox, rootFontSize: CGFloat, textWritingMode: ReaderWritingMode,
        viewportHeight: CGFloat?, viewportWidth: CGFloat?
    ) -> CGFloat? {
        if box.styleHeight.containsPercentage { return nil }
        guard let used = CSSLengthResolver.resolve(
            box.styleHeight, emBase: box.styleFontSize, remBase: rootFontSize, percentBase: 0,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth) else { return nil }
        let extras: CGFloat = box.styleBoxSizingBorderBox
            ? box.borders.top + box.borders.bottom + box.padding.top + box.padding.bottom : 0
        var height = max(0, used - extras)
        if let maximum = usedMaximumHeight(of: box, rootFontSize: rootFontSize,
                                           viewportHeight: viewportHeight, viewportWidth: viewportWidth) {
            height = min(height, max(0, maximum - extras))
        }
        if let minimum = usedMinimumHeight(of: box, rootFontSize: rootFontSize, writingMode: .horizontal,
                                           textWritingMode: textWritingMode,
                                           viewportHeight: viewportHeight, viewportWidth: viewportWidth) {
            height = max(height, minimum - extras)
        }
        return height
    }

    /// A block's `min-height` as a length, viewport units resolved as its `height` is (a
    /// vertical chapter's `min-width`, its units swapped with the axes by `LogicalFlow.style`);
    /// nil for none and for a percentage, which an indefinite containing block's height
    /// computes to zero. Out of line: `layOut` recurses once per level of nesting.
    @inline(never)
    static func usedMinimumHeight(of box: BlockBox, rootFontSize: CGFloat, writingMode: ReaderWritingMode,
                                  textWritingMode: ReaderWritingMode?,
                                  viewportHeight: CGFloat?, viewportWidth: CGFloat?) -> CGFloat? {
        guard let minimum = box.styleMinHeight, !minimum.containsPercentage else { return nil }
        return CSSLengthResolver.resolve(minimum, emBase: box.styleFontSize, remBase: rootFontSize, percentBase: 0,
                                         viewportHeight: viewportHeight, viewportWidth: viewportWidth)
    }

    /// A block's `max-height` as a length, as `usedMinimumHeight` resolves the minimum: nil
    /// for none and for a percentage, which an indefinite containing block's height leaves
    /// as none. In vertical text, a `max-width`: WKWebView (iOS 27.2) holds the box at
    /// `max-width: 40px` and the text runs on past it, under the next block.
    @inline(never)
    static func usedMaximumHeight(of box: BlockBox, rootFontSize: CGFloat,
                                  viewportHeight: CGFloat?, viewportWidth: CGFloat?) -> CGFloat? {
        guard let maximum = box.style.maxHeight, !maximum.containsPercentage else { return nil }
        return CSSLengthResolver.resolve(maximum, emBase: box.styleFontSize, remBase: rootFontSize, percentBase: 0,
                                         viewportHeight: viewportHeight, viewportWidth: viewportWidth)
    }

    /// Lays out an absolutely positioned child of `box` and places it (horizontal writing).
    /// A function of its own, not a branch of `layOut`: every local here would otherwise
    /// widen the frame of a function that recurses once per level of nesting, on threads
    /// with a 512 KB stack.
    private static func layOutAbsolutelyPositioned(
        _ child: BlockBox, in box: BlockBox, rootFontSize: CGFloat, textWritingMode: ReaderWritingMode?,
        sourceText: String, fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?,
        cjkTypographyStyle: CJKTypographyStyle?, fragmentHeight: CGFloat?,
        viewportHeight: CGFloat?, viewportWidth: CGFloat?, viewport: BrowserViewportLayoutState?
    ) {
        // Out of the flow (CSS 2.1 §9.6): it takes no room, and no
        // margin or float of this box's content meets it. Its
        // containing block is this box's padding box (§10.1), which
        // admission guarantees is positioned (`PositionSupport`).
        let paddingBoxWidth = box.contentSize.width + box.padding.left + box.padding.right
        func used(_ length: CSSLength?) -> CGFloat? {
            guard let length else { return nil }
            return CSSLengthResolver.resolve(
                length, emBase: child.style.fontSize, remBase: rootFontSize, percentBase: paddingBoxWidth,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        }
        let left = used(child.style.insetLeft), right = used(child.style.insetRight)
        // Both sides given and no width: the box fills what is between them (§10.3.7).
        var available = paddingBoxWidth
        if child.style.width == .auto, let left, let right { available = max(0, paddingBoxWidth - left - right) }
        layOut(
            root: child, containerWidth: available, rootFontSize: rootFontSize,
            writingMode: .horizontal, textWritingMode: textWritingMode,
            floatContext: nil, blockOffsetY: 0, sourceText: sourceText,
            fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
            fragmentHeight: fragmentHeight,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
        )
        let size = child.frame.rawValue.size
        let x: CGFloat
        if let left {
            x = -box.padding.left + left + child.margins.left
        } else {
            x = box.contentSize.width + box.padding.right - (right ?? 0) - child.margins.right - size.width
        }
        let y = -box.padding.top + (used(child.style.insetTop) ?? 0) + child.margins.top
        child.logicalInlineOrigin = x
        child.logicalBlockOrigin = y
        child.frame = ParentLocalRect(rawValue: CGRect(origin: CGPoint(x: x, y: y), size: size))
    }

    /// Places the absolutely positioned children of `box` pinned by `bottom` and not `top`,
    /// once its height is known: the bottom of the margin box `bottom` above the bottom of
    /// its padding box (CSS 2.1 §10.6.4). In vertical text, on the transposed axes, a box
    /// pinned by its `left`. Measured, WKWebView iOS 27.2, the app's S038.
    @inline(never)
    private static func placeBottomPinned(in box: BlockBox, rootFontSize: CGFloat,
                                          viewportHeight: CGFloat?, viewportWidth: CGFloat?) {
        for child in box.children where child.isAbsolutelyPositioned {
            guard let bottom = child.style.insetBottom,
                  let used = CSSLengthResolver.resolve(
                      bottom, emBase: child.style.fontSize, remBase: rootFontSize, percentBase: 0,
                      viewportHeight: viewportHeight, viewportWidth: viewportWidth)
            else { continue }
            let frame = child.frame.rawValue
            let end = box.contentSize.height + box.padding.bottom - used - child.margins.bottom
            if child.style.insetTop != nil {
                // Pinned by both with no height, it spans between them (CSS 2.1 §10.6.4); with
                // one, `bottom` is ignored.
                guard child.style.height == .auto, child.style.maxHeight == nil else { continue }
                let height = max(0, end - frame.minY)
                child.contentSize.height = max(0, height - child.padding.top - child.padding.bottom
                    - child.borders.top - child.borders.bottom)
                child.frame = ParentLocalRect(rawValue: CGRect(x: frame.minX, y: frame.minY,
                                                               width: frame.width, height: height))
                // Its own boxes pinned by `bottom` were placed against the height it had.
                placeBottomPinned(in: child, rootFontSize: rootFontSize,
                                  viewportHeight: viewportHeight, viewportWidth: viewportWidth)
                continue
            }
            let y = end - frame.height
            child.logicalBlockOrigin = y
            child.frame = ParentLocalRect(rawValue: CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height))
        }
    }

    /// The most of the block axis a picture may take. A page's extent in paged layout. In
    /// continuous layout of vertical text, which scrolls sideways, the screen's: a column is as
    /// tall as the screen, so a portrait picture fitted only to the column came out wider than
    /// the screen (a 1442×2048 cover, 550pt across a 440pt screen) and showed in two halves.
    /// Continuous horizontal layout has no limit: the column is as wide as the screen, and a
    /// picture taller than it is a long strip meant to be scrolled.
    static func pictureBlockLimit(fragmentHeight: CGFloat?, viewportHeight: CGFloat?,
                                  textWritingMode: ReaderWritingMode) -> CGFloat? {
        if let fragmentHeight { return fragmentHeight }
        guard textWritingMode != .horizontal, let viewportHeight, viewportHeight > 0 else { return nil }
        return viewportHeight
    }

    private static func resolveBlockReplacedSize(
        in box: BlockBox,
        containingInlineSize: CGFloat,
        rootFontSize: CGFloat,
        textWritingMode: ReaderWritingMode,
        continuousPictureBlockLimit: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil,
        containingBlock: BlockBox? = nil
    ) {
        // A table with captions: its width, decided in this containing block
        // too, is what its margins are resolved against.
        if box.isTableWrapper {
            TableLayout.sizeWrapper(box, containerWidth: containingInlineSize, rootFontSize: rootFontSize,
                                    viewportWidth: viewportWidth, viewportHeight: viewportHeight)
            return
        }
        guard let attachment = box.imageAttachment else { return }
        if let containingBlock {
            box.imageContainingHeight = definiteContentHeight(
                of: percentageHeightBlock(containingBlock), rootFontSize: rootFontSize, textWritingMode: textWritingMode,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        }
        var usedSize = resolveReplacedSize(
            intrinsic: intrinsicSize(of: attachment.image, textWritingMode: textWritingMode),
            style: box.style,
            containerWidth: containingInlineSize,
            rootFontSize: rootFontSize,
            containerHeight: box.imageContainingHeight,
            viewportHeight: viewportHeight,
            viewportWidth: viewportWidth,
            textWritingMode: textWritingMode
        )
        // Paged layout fits a block picture to its page in PageWalker; continuous vertical
        // layout has no later stage, so the screen's limit applies here.
        if let limit = continuousPictureBlockLimit, usedSize.height > limit {
            usedSize = CGSize(width: max(1, usedSize.width * limit / usedSize.height), height: limit)
        }
        guard usedSize != attachment.usedSize else { return }
        box.imageAttachment = AtomicInline(
            source: attachment.source,
            image: attachment.image,
            usedSize: usedSize,
            nodeID: attachment.nodeID,
            linkTarget: attachment.linkTarget
        )
    }

    private static func resolveInlineReplacedSizes(
        _ runs: [InlineRun],
        in containingBlock: BlockBox,
        containingInlineSize: CGFloat,
        rootFontSize: CGFloat,
        textWritingMode: ReaderWritingMode,
        fragmentHeight: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil
    ) -> [InlineRun] {
        guard runs.contains(where: { run in
            run.atomic != nil || run.ruby.map { unit in
                unit.base.contains { $0.atomic != nil } || unit.annotation.hasPicture
                    || unit.inner.contains { $0.annotation.hasPicture }
            } == true
        }) else { return runs }
        let containerHeight = definiteContentHeight(
            of: percentageHeightBlock(containingBlock), rootFontSize: rootFontSize, textWritingMode: textWritingMode,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth)
        /// The picture at its used size, or nil when that is the size it has.
        func sized(_ atomic: AtomicInline, style: ComputedStyle) -> AtomicInline? {
            var usedSize = resolveReplacedSize(
                intrinsic: intrinsicSize(of: atomic.image, textWritingMode: textWritingMode),
                style: style,
                containerWidth: containingInlineSize,
                rootFontSize: rootFontSize,
                containerHeight: containerHeight,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth,
                textWritingMode: textWritingMode
            )
            // An inline image taller than a full fragment must scale here, not
            // in PageWalker: line breaking, alignment, and line metrics all read
            // the used size, and a later shrink would leave them stale.
            if let limit = pictureBlockLimit(fragmentHeight: fragmentHeight, viewportHeight: viewportHeight,
                                             textWritingMode: textWritingMode), usedSize.height > limit {
                usedSize = ObjectFit.fitted(usedSize, width: usedSize.width, height: limit,
                                            keepsRatio: style.objectFit == .fill)
            }
            let descent = textWritingMode == .horizontal
                ? baselineDescent(of: atomic.image, usedHeight: usedSize.height)
                : usedSize.height / 2
            guard usedSize != atomic.usedSize || descent != atomic.descent else { return nil }
            return AtomicInline(
                source: atomic.source,
                image: atomic.image,
                usedSize: usedSize,
                nodeID: atomic.nodeID,
                linkTarget: atomic.linkTarget,
                descent: descent
            )
        }
        return runs.map { run in
            if var unit = run.ruby {
                // A gaiji in a ruby's base or a reading is sized as any inline picture is,
                // its em the reading's in a reading.
                var changed = false
                for index in unit.base.indices {
                    if let atomic = unit.base[index].atomic, let used = sized(atomic, style: unit.base[index].style) {
                        unit.base[index].atomic = used
                        changed = true
                    }
                }
                func resolve(_ annotation: inout RubyAnnotation) {
                    for index in annotation.pieces.indices {
                        if let atomic = annotation.pieces[index].atomic,
                           let used = sized(atomic, style: annotation.pieces[index].style) {
                            annotation.pieces[index].atomic = used
                            changed = true
                        }
                    }
                }
                resolve(&unit.annotation)
                for index in unit.inner.indices { resolve(&unit.inner[index].annotation) }
                guard changed else { return run }
                var resolved = run
                resolved.ruby = unit
                return resolved
            }
            guard let atomic = run.atomic, let used = sized(atomic, style: run.style) else { return run }
            var resolved = InlineRun(
                text: run.text,
                style: run.style,
                sourceRange: run.sourceRange,
                nodeID: run.nodeID,
                linkTarget: run.linkTarget,
                isHardBreak: run.isHardBreak,
                atomic: used
            )
            resolved.attributedSource = run.attributedSource
            resolved.inlineDecorations = run.inlineDecorations
            resolved.decorationEdge = run.decorationEdge
            return resolved
        }
    }
}

extension BlockLayout {
    /// How far a horizontal inline picture laid out `usedHeight` tall reaches below the
    /// baseline: the share of its height the image says is below it
    /// (`withBaselineOffset(fromBottom:)`, what a host's formula picture carries), or
    /// none, its bottom on the baseline (CSS 2.1 §10.8.1). A picture from a book has no
    /// offset. AppKit images carry none.
    @inline(never)
    static func baselineDescent(of image: PlatformImage, usedHeight: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        guard let offset = image.baselineOffsetFromBottom, image.size.height > 0 else { return 0 }
        let share = min(max(offset / image.size.height, 0), 1)
        return usedHeight * share
        #else
        return 0
        #endif
    }

    /// Boxes whose margins never collapse with their children's (CSS 2.1
    /// §8.3.1): floats, inline-blocks and table cells. The root is not among
    /// them here: the page walker reads its folded block-start margin as the
    /// page's inset.
    static func establishesBlockFormattingContext(_ box: BlockBox) -> Bool {
        box.style.isFloated || box.isInlineBlock || box.style.display == .tableCell
            || box.isAbsolutelyPositioned || box.flexItem != nil || box.style.isFlexContainer
    }

    private static func laysOutFlexItems(_ box: BlockBox, writingMode: ReaderWritingMode) -> Bool {
        box.styleIsFlexContainer && writingMode == .horizontal && box.imageAttachment == nil
    }

    /// A child `layOutFlexItems` has already placed.
    @inline(never)
    private static func isLaidOutFlexItem(_ child: BlockBox, of parent: BlockBox, writingMode: ReaderWritingMode) -> Bool {
        child.flexItem != nil && laysOutFlexItems(parent, writingMode: writingMode)
    }

    @inline(never)
    private static func layOutFlexItems(
        of box: BlockBox, writingMode: ReaderWritingMode, into cursorBlock: inout CGFloat,
        rootFontSize: CGFloat, textWritingMode: ReaderWritingMode?, sourceText: String,
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?, cjkTypographyStyle: CJKTypographyStyle?,
        fragmentHeight: CGFloat?, viewportHeight: CGFloat?, viewportWidth: CGFloat?,
        viewport: BrowserViewportLayoutState?
    ) {
        guard laysOutFlexItems(box, writingMode: writingMode) else { return }
        cursorBlock = FlexLayout.layOutItems(of: box, env: FlexLayout.Environment(
            rootFontSize: rootFontSize, textWritingMode: textWritingMode, sourceText: sourceText,
            fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
            fragmentHeight: fragmentHeight, viewportHeight: viewportHeight, viewportWidth: viewportWidth,
            viewport: viewport))
    }

    /// A picture's used size in a container `containingInlineSize` wide, for
    /// `FlexLayout`, which sizes a picture item before it lays it out.
    static func resolvePictureSize(in box: BlockBox, containingInlineSize: CGFloat, env: FlexLayout.Environment) {
        resolveBlockReplacedSize(
            in: box, containingInlineSize: containingInlineSize, rootFontSize: env.rootFontSize,
            textWritingMode: env.textWritingMode ?? .horizontal,
            viewportHeight: env.viewportHeight, viewportWidth: env.viewportWidth)
    }

    /// A laid-out box of no block extent whose own block-start and block-end
    /// margins adjoin (CSS 2.1 §8.3.1): no line, picture, marker or table, no
    /// height or minimum height of its own, and no formatting context that
    /// would keep its margins in. Floats inside it are out of its flow.
    static func isSelfCollapsing(_ box: BlockBox) -> Bool {
        guard box.lines.isEmpty, box.inlineRuns.isEmpty, box.imageAttachment == nil,
              box.unanchoredListMarker == nil,
              box.style.height.isAutoForMarginCollapsing,
              box.style.cssClear == .none,
              !box.isAbsolutelyPositioned,
              !establishesBlockFormattingContext(box) else { return false }
        switch box.style.minHeight {
        case nil, .auto?: break
        default: return false
        }
        switch box.style.display {
        case .table, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow, .tableCell: return false
        default: break
        }
        return box.children.allSatisfy { $0.isOutOfFlow || isSelfCollapsing($0) }
    }
}

extension CSSLength {
    /// A percentage height has no definite containing block in normal flow and
    /// behaves as auto (see the height resolution below).
    fileprivate var isAutoForMarginCollapsing: Bool {
        if case .auto = self { return true }
        return containsPercentage
    }

    /// A percentage, alone or in `calc()`: on the block axis, against a containing block
    /// whose height normal flow leaves indefinite, the property is auto (a limit none), as
    /// WKWebView (iOS 27.2) leaves `width: calc(50% - 10px)` in vertical text.
    var containsPercentage: Bool {
        switch self {
        case .percent: return true
        case .calc(let sum): return sum.percent != 0
        default: return false
        }
    }
}

enum Margins {
    /// CSS block-axis margin collapsing between adjoining margins:
    /// - both positive → the larger
    /// - both negative → the more negative
    /// - mixed signs → their sum
    static func collapse(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        if a >= 0 && b >= 0 { return max(a, b) }
        if a < 0 && b < 0 { return min(a, b) }
        return a + b
    }
}
