import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// One chapter laid out as a CONTINUOUS flow — the scroll reader's counterpart
/// to `PageFragmentation`.
///
/// The two reading modes differ only in what a fragmentainer is:
///
///   paged  → fragmentainer = one page   → many `PageFragments`
///   scroll → fragmentainer = the chapter → one `BrowserScrollDocument`
///
/// Same box tree, same `PageWalker`, same geometry rules. Scroll mode does not
/// get a second layout path, and it does NOT slice content into layout units:
/// slicing content to fit a rendering surface is what the legacy engine has to
/// do because a `CTFrame` cannot be arbitrarily tall. A browser has no such
/// notion — its document is continuous and the viewport moves over it. Anything
/// that looks like a slice in scroll mode is a PAINT TILE (a window onto this
/// document), never a piece of layout.
public struct BrowserScrollDocument {
    public let contentWidth: CGFloat
    public var contentSize: CGSize { CGSize(width: contentWidth, height: contentHeight) }

    init(displayList: DisplayList, contentHeight: CGFloat, sourceText: String,
         anchorOffsets: [String: Int], linkAnchors: [Int: LinkAnchorInfo], contentWidth: CGFloat = 0) {
        self.displayList = displayList; self.contentHeight = contentHeight; self.sourceText = sourceText
        self.anchorOffsets = anchorOffsets; self.linkAnchors = linkAnchors; self.contentWidth = contentWidth
    }


    /// Every display item of the chapter, in DOCUMENT coordinates: y = 0 is the
    /// top of the chapter's content, x already includes the reader's left inset
    /// so a tile can paint an item by translating on the block axis alone.
    public let displayList: DisplayList
    /// Total block-axis extent of the chapter, including the reader's top and
    /// bottom content insets. This is the chapter's height in the scroll view.
    public let contentHeight: CGFloat
    /// Collapsed chapter text the display items' `sourceRange`s point into.
    public let sourceText: String
    /// Anchor id → source offset (shared with TOC / search / restore).
    public let anchorOffsets: [String: Int]
    /// nodeID → owning `<a href>`, for link interaction regions.
    public let linkAnchors: [Int: LinkAnchorInfo]

    public static var empty: BrowserScrollDocument { BrowserScrollDocument(
        displayList: .empty, contentHeight: 0, sourceText: "",
        anchorOffsets: [:], linkAnchors: [:]
    ) }

    /// Lays the chapter out into one unpaginated flow.
    ///
    /// The walker runs with NO fragmentainer bottom (`isContinuous`), so the
    /// paging rules never fire — scroll mode does not get a walker of its own
    /// that could drift from the paged one, and it is not handed a "tall enough"
    /// page either. The chapter's height is then whatever the placed content
    /// actually reaches, measured rather than predicted.
    static func make(
        pipeline: BrowserLayoutDocument.BrowserLayoutPipelineResult,
        contentWidth: CGFloat,
        contentInsets: PlatformEdgeInsets,
        writingMode: ReaderWritingMode = .horizontal,
        imageLoader: ((String) -> PlatformImage?)? = nil,
        rootFontSize: CGFloat = 16
    ) -> BrowserScrollDocument {
        let logicalInsets = LogicalFlow.insets(contentInsets, mode: writingMode)
        let inlineExtent = writingMode == .horizontal ? contentWidth : pipeline.contentSize.height
        let canvasWidth = inlineExtent + logicalInsets.left + logicalInsets.right
        var walker = PageWalker(
            box: pipeline.rootBox,
            pageSize: CGSize(width: canvasWidth, height: 1),
            contentInsets: logicalInsets,
            isContinuous: true
        )
        var fragments: [Fragment] = []
        while let page = walker.layoutNextPage() {
            fragments.append(contentsOf: page.fragments)
        }
        if let imageLoader {
            fragments = BoxBackgroundLayer.resolvingImages(fragments, imageLoader: imageLoader, remBase: rootFontSize)
        }

        let list = DisplayListBuilder.build(
            for: PageFragments(
                index: 0,
                pageRect: PageLocalRect(rawValue: CGRect(
                    x: 0, y: 0, width: canvasWidth, height: 1
                )),
                fragments: fragments
            ),
            sourceText: pipeline.sourceText
        )
        let contentBottom = list.items.reduce(CGFloat(0)) { acc, item in
            switch item {
            case .text(let t): return max(acc, t.rect.maxY)
            // What a client paints past a box (`BrowserHostDecoration.inkOutset`) is content.
            case .fill(let f): return max(acc, f.inkRect.maxY)
            case .image(let i): return max(acc, i.rect.maxY)
            }
        }
        let extent = contentBottom + logicalInsets.bottom
        let physicalPage = LogicalFlow.page(PageFragments(index: 0,
            pageRect: PageLocalRect(rawValue: CGRect(x: 0, y: 0, width: canvasWidth, height: extent)),
            fragments: fragments), mode: writingMode, documentBlockExtent: extent)
        return BrowserScrollDocument(
            displayList: writingMode == .horizontal ? list : DisplayListBuilder.build(for: physicalPage, sourceText: pipeline.sourceText),
            contentHeight: writingMode == .horizontal ? extent : canvasWidth,
            sourceText: pipeline.sourceText,
            anchorOffsets: pipeline.anchorOffsets,
            linkAnchors: pipeline.linkAnchors, contentWidth: writingMode == .horizontal ? canvasWidth : extent
        )
    }

    // MARK: - Viewport queries

    /// The display items intersecting a document-space rect, with their rects
    /// translated into that rect's local space.
    ///
    /// This is the whole of "rendering" in scroll mode: no relayout, no slicing,
    /// no per-tile display list to keep in sync — a tile is a window, and this
    /// is the window's contents. Items are returned in document order so paint
    /// order (backgrounds before text) is preserved.
    public func items(in documentRect: CGRect) -> DisplayList {
        displayList.items(in: documentRect)
    }

    /// Link regions for the whole chapter, in DOCUMENT coordinates. A tile
    /// hit-tests by offsetting the touch point, so one region set serves every
    /// tile and no region is ever rebuilt per tile.
    public func interactionRegions(spineIndex: Int) -> LinkInteractionRegionSet {
        LinkInteractionRegionSet.build(
            from: displayList, spineIndex: spineIndex, anchors: linkAnchors
        )
    }

    /// Physical document-space point for restoring a source position in either
    /// writing mode. Vertical hosts move along x from the document's right edge.
    /// Existing documentY/charOffset(atDocumentY:) remain horizontal-host helpers.
    public func documentPoint(forCharOffset offset: Int) -> CGPoint? {
        for item in displayList.items {
            guard case .text(let text) = item,
                  NSLocationInRange(offset, text.sourceRange) else { continue }
            return text.writingMode == .horizontal
                ? CGPoint(x: text.rect.minX, y: text.rect.minY)
                : CGPoint(x: text.rect.maxX, y: text.rect.minY)
        }
        return nil
    }

    /// Document-space y of the first item at or after `charOffset` — the scroll
    /// position that shows a source offset. Restoring a reading position, a TOC
    /// jump and a link target all land here.
    public func documentY(forCharOffset charOffset: Int) -> CGFloat {
        var best: CGFloat?
        var last: (end: Int, y: CGFloat)?
        for item in displayList.items {
            guard let (range, rect) = Self.sourceGeometry(item) else { continue }
            if NSLocationInRange(charOffset, range) || (range.length == 0 && range.location == charOffset) { return rect.minY }
            if range.location >= charOffset {
                best = min(best ?? rect.minY, rect.minY)
            } else if NSMaxRange(range) > last?.end ?? -1 {
                last = (NSMaxRange(range), rect.minY)
            }
        }
        // Past every item — the chapter's end, where an id with nothing after it sits — is
        // shown where the last character is: the first item that ends last, as the search
        // above finds for that character (a ruby's base, not its reading under it).
        return best ?? last?.y ?? 0
    }

    /// The source offset at a document-space y — the inverse of
    /// `documentY(forCharOffset:)`, for reporting reading progress while
    /// scrolling.
    public func charOffset(atDocumentY y: CGFloat) -> Int {
        var best: (distance: CGFloat, offset: Int)?
        for item in displayList.items {
            guard let (offset, rect) = Self.place(of: item) else { continue }
            let distance = y < rect.minY ? rect.minY - y : max(0, y - rect.maxY)
            if best == nil || distance < best!.distance {
                best = (distance, offset)
            }
        }
        return best?.offset ?? 0
    }

    /// The place in the source an item shows: its first character. Text the client added
    /// shows the last character of the unit it stands with (`BrowserTextSupplement`), so a
    /// place read off the text scrolls back to the unit, not past its text to the next unit.
    private static func place(of item: DisplayItem) -> (Int, CGRect)? {
        if case .text(let text) = item, text.isAddedContent {
            return (max(0, text.sourceRange.location - 1), text.rect.rawValue)
        }
        return sourceGeometry(item).map { ($0.0.location, $0.1) }
    }
    private static func sourceGeometry(_ item: DisplayItem) -> (NSRange, CGRect)? {
        switch item {
        case .text(let text) where text.sourceRange.length > 0:
            return (text.sourceRange, text.rect.rawValue)
        case .image(let image) where !image.isBackgroundPaint:
            return (image.sourceRange, image.rect.rawValue)
        default: return nil
        }
    }

}


extension DisplayList {
    public func items(in documentRect: CGRect, filteringItems: Bool = true) -> DisplayList {
        var result: [DisplayItem] = []
        for item in items {
            switch item {
            case .text(let t):
                // A 縦中横 cell is selected over its column: a tile its column reaches holds it.
                guard !filteringItems || t.hitRect.intersects(documentRect) else { continue }
                var translated = DisplayTextItem(
                    sourceRange: t.sourceRange, nodeID: t.nodeID, linkTarget: t.linkTarget,
                    writingMode: t.writingMode,
                    rect: PageLocalRect(rawValue: t.rect.rawValue.offsetBy(
                        dx: -documentRect.minX, dy: -documentRect.minY
                    )),
                    baselineY: t.baselineY - (t.writingMode == .horizontal ? documentRect.minY : documentRect.minX),
                    font: t.font, color: t.color, text: t.text, ctLine: t.ctLine,
                    sourceMapping: t.sourceMapping,
                    renderedTextOverride: t.renderedTextOverride
                )
                translated.preparedDrawing = t.preparedDrawing
                translated.isListCounter = t.isListCounter
                translated.isAddedContent = t.isAddedContent
                translated.combinedUpright = t.combinedUpright.map {
                    CombinedUprightColumn(rect: $0.rect.offsetBy(dx: -documentRect.minX, dy: -documentRect.minY))
                }
                translated.textDecorations = t.textDecorations
                translated.textEmphasis = t.textEmphasis
                result.append(.text(translated))
            case .fill(let f):
                guard !filteringItems || f.inkRect.intersects(documentRect) else { continue }
                var item = DisplayFillItem(
                    rect: PageLocalRect(rawValue: f.rect.rawValue.offsetBy(
                        dx: -documentRect.minX, dy: -documentRect.minY
                    )),
                    color: f.color, cornerRadius: f.cornerRadius,
                    borderTop: f.borderTop, borderBottom: f.borderBottom,
                    borderLeft: f.borderLeft, borderRight: f.borderRight,
                    nodeID: f.nodeID, writingMode: f.writingMode,
                    fragmentPosition: f.fragmentPosition,
                    isBackgroundPaint: f.isBackgroundPaint,
                    followsTextColor: f.followsTextColor
                )
                item.backgroundImage = f.backgroundImage
                item.backgroundTiling = f.backgroundTiling?.offsetBy(dx: -documentRect.minX, dy: -documentRect.minY)
                item.hostDecoration = f.hostDecoration
                result.append(.fill(item))
            case .image(let i):
                guard !filteringItems || (i.tiling?.clip ?? i.rect.rawValue).intersects(documentRect) else { continue }
                var item = DisplayImageItem(
                    source: i.source, image: i.image, sourceRange: i.sourceRange,
                    nodeID: i.nodeID, linkTarget: i.linkTarget, writingMode: i.writingMode,
                    rect: PageLocalRect(rawValue: i.rect.rawValue.offsetBy(
                        dx: -documentRect.minX, dy: -documentRect.minY
                    )),
                    alt: i.alt, isBackgroundPaint: i.isBackgroundPaint
                )
                item.tiling = i.tiling?.offsetBy(dx: -documentRect.minX, dy: -documentRect.minY)
                result.append(.image(item))
            }
        }
        return DisplayList(items: result)
    }

}
