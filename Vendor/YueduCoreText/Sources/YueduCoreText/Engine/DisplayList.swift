import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Display items carry PAGE CANVAS-local rects (Phase 2C contract).
/// The canvas equals the actual page viewport.
public enum DisplayItem {
    case text(DisplayTextItem)
    case fill(DisplayFillItem)
    case image(DisplayImageItem)
}

final class TextDrawingResources {
    let attributed: NSAttributedString
    let line: CTLine
    init(_ item: DisplayTextItem) {
        attributed = item.attributedText
        line = CTLineCreateWithAttributedString(attributed)
    }
    /// The same drawing text with a line of the caller's own. Core Text layout
    /// objects are used by one thread at a time; the attributed text is immutable.
    init(copying other: TextDrawingResources) {
        attributed = other.attributed
        line = CTLineCreateWithAttributedString(attributed)
    }
}

public struct DisplayTextItem {
    // Populated only by viewport preparation. Geometry translations preserve
    // this immutable artifact; theme/config changes produce new display items.
    var preparedDrawing: TextDrawingResources?

    public let sourceRange: NSRange
    public let nodeID: Int
    public let linkTarget: String?
    public let writingMode: ReaderWritingMode
    public let rect: PageLocalRect
    /// Physical baseline y in horizontal mode; physical baseline x in vertical-rl.
    /// Kept under its original name for source compatibility.
    public let baselineY: CGFloat
    public let font: PlatformFont
    public let color: PlatformColor
    /// The visible text slice (for rendering and hit-testing).
    public let text: String
    /// The shaped line this run belongs to (untrimmed line range), for
    /// precise string-index → typographic-offset mapping.
    public let ctLine: CTLine?
    public let sourceMapping: TextSourceMapping
    public let renderedTextOverride: String?
    /// CSS `transform: rotate()` from the nearest transformed ancestor box;
    /// applied at draw time only. See `PaintTransform`.
    public var paintTransform: PaintTransform? = nil
    /// A list item's counter (`isListMarker`).
    var isListCounter = false
    /// Text the client added (`BrowserTextSupplement`): it holds no character of the source and
    /// stands where its unit ends.
    public internal(set) var isAddedContent = false
    /// A 縦中横 cell's column, for a cell.
    var combinedUpright: CombinedUprightColumn? = nil
    /// A 縦中横 cell (`text-combine-upright`): horizontal text standing upright in a vertical-rl
    /// column. Its `writingMode` is horizontal and its `rect` only as wide as its glyphs; a
    /// range in it is selected and annotated as the column's (`selectionRects(for:)`).
    public var isCombinedUpright: Bool { combinedUpright != nil }
    /// CSS text decorations, relative to the baseline and the inline start.
    var textDecorations: [TextDecorationPaint] = []
    /// CSS emphasis marks, relative to the baseline (`TextEmphasisPainter`).
    var textEmphasis: TextEmphasisPaint? = nil

    /// Every character of the item is one the client hid (`InlineRun.ZeroWidthLead.hidden`): a
    /// box of no size, drawn as nothing.
    var isHiddenText: Bool {
        guard sourceRange.length > 0, let ctLine, case .linear(let shaped) = sourceMapping else { return false }
        var covered = 0
        for run in CTLineGetGlyphRuns(ctLine) as! [CTRun] {
            let range = CTRunGetStringRange(run)
            let overlap = NSIntersectionRange(shaped, NSRange(location: range.location, length: range.length))
            guard overlap.length > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
            guard attributes[InlineLayout.hiddenCharacter] as? Bool == true else { return false }
            covered += overlap.length
        }
        return covered == shaped.length
    }

    /// Recover the exact attributes used by shaping instead of discarding
    /// kern, synthetic bold, and regex styles when constructing the draw list.
    public var attributedText: NSAttributedString {
        var presentation = text.replacingOccurrences(of: "\u{00AD}", with: "\u{2060}")
        if case .linear(let range) = sourceMapping, let ctLine {
            let hasHyphen = (CTLineGetGlyphRuns(ctLine) as! [CTRun]).contains { run in
                let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                let r = CTRunGetStringRange(run)
                return attributes[TextBreakingAttributes.visibleHyphen] as? Bool == true
                    && NSIntersectionRange(range, NSRange(location:r.location,length:r.length)).length > 0
            }
            if hasHyphen {
                if range.length > sourceRange.length { presentation += "-" }
                else if presentation.hasSuffix("\u{2060}") { presentation.removeLast(); presentation += "-" }
            }
        }
        let result = NSMutableAttributedString(string: presentation, attributes: [
            .font: font, .foregroundColor: color,
        ])
        guard let ctLine else { return result }
        let shapedRange: NSRange
        switch sourceMapping {
        case .linear(let range), .annotation(let range): shapedRange = range
        case .wholeRange:
            let range = CTLineGetStringRange(ctLine)
            shapedRange = NSRange(location: range.location, length: range.length)
        }
        for run in CTLineGetGlyphRuns(ctLine) as! [CTRun] {
            let runRange = CTRunGetStringRange(run)
            let overlap = NSIntersectionRange(
                shapedRange, NSRange(location: runRange.location, length: runRange.length)
            )
            guard overlap.length > 0 else { continue }
            let local = NSIntersectionRange(
                NSRange(location: overlap.location - shapedRange.location, length: overlap.length),
                NSRange(location: 0, length: result.length)
            )
            guard local.length > 0 else { continue }
            var attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
            // A character the client hid was shaped as a box of no size, U+FFFC
            // (`InlineRun.ZeroWidthLead.hidden`): drawing the source text under it would paint it.
            if attributes[InlineLayout.hiddenCharacter] as? Bool == true {
                result.replaceCharacters(in: local, with: String(repeating: "\u{FFFC}", count: local.length))
            }
            // Theme-only redraws recolor inherited text, while explicit regex
            // foreground colors remain part of the immutable rule snapshot.
            if attributes[BrowserTextAttributes.preservedForeground] == nil {
                attributes[.foregroundColor] = color
            }
            result.setAttributes(attributes, range: local)
        }
        return result
    }

    public init(
        sourceRange: NSRange,
        nodeID: Int,
        linkTarget: String?,
        writingMode: ReaderWritingMode,
        rect: PageLocalRect,
        baselineY: CGFloat,
        font: PlatformFont,
        color: PlatformColor,
        text: String,
        ctLine: CTLine?,
        sourceMapping: TextSourceMapping? = nil,
        renderedTextOverride: String? = nil
    ) {
        self.sourceRange = sourceRange
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.writingMode = writingMode
        self.rect = rect
        self.baselineY = baselineY
        self.font = font
        self.color = color
        self.text = text
        self.ctLine = ctLine
        self.sourceMapping = sourceMapping ?? .linear(shapedRange: sourceRange)
        self.renderedTextOverride = renderedTextOverride
    }
}

/// A bordered box: background fill + full four-edge border + radius.
/// Phase 2C: one fill item carries the COMPLETE paint representation —
/// dotted/dashed borders render all four sides, never a lone top line.
public struct DisplayFillItem {
    public let rect: PageLocalRect
    public let color: PlatformColor
    public let cornerRadius: CGFloat
    public let borderTop: BorderEdge
    public let borderBottom: BorderEdge
    public let borderLeft: BorderEdge
    public let borderRight: BorderEdge
    public let nodeID: Int
    public let writingMode: ReaderWritingMode
    public let fragmentPosition: BlockDecorationFragmentPosition
    /// See `FillFragment.isBackgroundPaint` — the authored page surface, which
    /// a reader-chosen background image replaces.
    public let isBackgroundPaint: Bool
    /// See `FillFragment.followsTextColor` — a list marker's bullet.
    public let followsTextColor: Bool
    public var paintTransform: PaintTransform? = nil
    /// The element's own `background-image` and where its tiles go: drawn over
    /// `color` and under the borders, inside `backgroundTiling.clip` (the
    /// border box). nil for a box without one, and for the page canvas, whose
    /// image is an `isBackgroundPaint` image item.
    public var backgroundImage: PlatformImage? = nil
    public var backgroundTiling: BackgroundTiling? = nil
    /// What the client paints for the box (`BrowserHostDecoration`), through
    /// `DisplayList.draw`'s `hostDecoration`.
    public var hostDecoration: BrowserHostDecoration? = nil

    public init(
        rect: PageLocalRect,
        color: PlatformColor,
        cornerRadius: CGFloat,
        borderTop: BorderEdge,
        borderBottom: BorderEdge,
        borderLeft: BorderEdge,
        borderRight: BorderEdge,
        nodeID: Int,
        writingMode: ReaderWritingMode,
        fragmentPosition: BlockDecorationFragmentPosition = .single,
        isBackgroundPaint: Bool = false,
        followsTextColor: Bool = false
    ) {
        self.rect = rect
        self.color = color
        self.cornerRadius = cornerRadius
        self.borderTop = borderTop
        self.borderBottom = borderBottom
        self.borderLeft = borderLeft
        self.borderRight = borderRight
        self.nodeID = nodeID
        self.writingMode = writingMode
        self.fragmentPosition = fragmentPosition
        self.isBackgroundPaint = isBackgroundPaint
        self.followsTextColor = followsTextColor
    }

    public var hasVisibleBorder: Bool {
        borderTop.isVisible || borderBottom.isVisible || borderLeft.isVisible || borderRight.isVisible
    }

    /// Where the item paints: its rect, and past it as far as its host decoration paints.
    public var inkRect: CGRect {
        guard let outset = hostDecoration?.inkOutset, outset > 0 else { return rect.rawValue }
        return rect.rawValue.insetBy(dx: -outset, dy: -outset)
    }

    /// This item with its `inset`/`outset` edges resolved to the solid colours
    /// they paint. The edges here are physical, so this runs before a vertical
    /// item's edges are mapped to canonical sides.
    func resolvingBevelEdges() -> DisplayFillItem {
        let bevelled: Set<BorderStyle> = [.inset, .outset]
        guard [borderTop, borderBottom, borderLeft, borderRight].contains(where: { bevelled.contains($0.style) })
        else { return self }
        var resolved = DisplayFillItem(
            rect: rect, color: color, cornerRadius: cornerRadius,
            borderTop: borderTop.paintedBevel(topOrLeft: true),
            borderBottom: borderBottom.paintedBevel(topOrLeft: false),
            borderLeft: borderLeft.paintedBevel(topOrLeft: true),
            borderRight: borderRight.paintedBevel(topOrLeft: false),
            nodeID: nodeID, writingMode: writingMode, fragmentPosition: fragmentPosition,
            isBackgroundPaint: isBackgroundPaint, followsTextColor: followsTextColor
        )
        resolved.paintTransform = paintTransform
        resolved.backgroundImage = backgroundImage
        resolved.backgroundTiling = backgroundTiling
        resolved.hostDecoration = hostDecoration
        return resolved
    }
}

public struct DisplayImageItem {
    public let source: String
    public let image: PlatformImage?
    public let sourceRange: NSRange
    public let nodeID: Int
    public let linkTarget: String?
    public let writingMode: ReaderWritingMode
    public let rect: PageLocalRect
    public let alt: String?
    /// Painted CSS background — draws, never hit-tests. See `ImageFragment`.
    public let isBackgroundPaint: Bool
    public var paintTransform: PaintTransform? = nil
    /// A CSS background that repeats or is clipped: `rect` is its first tile
    /// and the drawer paints every tile inside `tiling.clip`. A picture whose
    /// `object-fit` is not `fill` has one too (since 0.37): `rect` is its box,
    /// `tiling.tile` where the picture is painted, clipped to the box. nil draws
    /// the image once in `rect`. A host that paints the list itself honours it.
    public var tiling: BackgroundTiling? = nil

    public init(
        source: String,
        image: PlatformImage?,
        sourceRange: NSRange,
        nodeID: Int,
        linkTarget: String?,
        writingMode: ReaderWritingMode,
        rect: PageLocalRect,
        alt: String?,
        isBackgroundPaint: Bool = false
    ) {
        self.source = source
        self.image = image
        self.sourceRange = sourceRange
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.writingMode = writingMode
        self.rect = rect
        self.alt = alt
        self.isBackgroundPaint = isBackgroundPaint
    }
}

public struct DisplayList {
    public init(items: [DisplayItem]) { self.items = items }
    public let items: [DisplayItem]
    public static var empty: DisplayList { DisplayList(items: []) }

    /// Exact paint and interaction equality for a retained rendering surface.
    /// A viewport revision elsewhere in the document does not dirty this surface.
    /// CTLine identity includes its immutable shaping attributes; a new line is
    /// conservatively treated as changed even when the plain text matches.
    public func hasSameContents(as other: DisplayList, geometryTolerance: CGFloat = 0) -> Bool {
        guard items.count == other.items.count else { return false }
        func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= geometryTolerance }
        func sameRect(_ a: PageLocalRect, _ b: PageLocalRect) -> Bool {
            same(a.minX, b.minX) && same(a.minY, b.minY)
                && same(a.rawValue.width, b.rawValue.width) && same(a.rawValue.height, b.rawValue.height)
        }
        return zip(items, other.items).allSatisfy { lhs, rhs in
            switch (lhs, rhs) {
            case (.text(let a), .text(let b)):
                return a.ctLine === b.ctLine && sameRect(a.rect, b.rect) && same(a.baselineY, b.baselineY)
                    && a.sourceRange == b.sourceRange && a.nodeID == b.nodeID && a.linkTarget == b.linkTarget
                    && a.writingMode == b.writingMode && a.font == b.font && a.color == b.color
                    && a.text == b.text && a.sourceMapping == b.sourceMapping
                    && a.renderedTextOverride == b.renderedTextOverride
                    && a.paintTransform == b.paintTransform
                    && (a.columnOfCell == nil) == (b.columnOfCell == nil)
                    && sameRect(PageLocalRect(rawValue: a.columnOfCell ?? .zero),
                                PageLocalRect(rawValue: b.columnOfCell ?? .zero))
            case (.fill(let a), .fill(let b)):
                return sameRect(a.rect, b.rect) && a.color == b.color && a.cornerRadius == b.cornerRadius
                    && a.borderTop == b.borderTop && a.borderBottom == b.borderBottom
                    && a.borderLeft == b.borderLeft && a.borderRight == b.borderRight
                    && a.nodeID == b.nodeID && a.writingMode == b.writingMode
                    && a.fragmentPosition == b.fragmentPosition && a.isBackgroundPaint == b.isBackgroundPaint
                    && a.followsTextColor == b.followsTextColor && a.paintTransform == b.paintTransform
                    && a.hostDecoration == b.hostDecoration
            case (.image(let a), .image(let b)):
                return a.image === b.image && a.source == b.source && sameRect(a.rect, b.rect)
                    && a.sourceRange == b.sourceRange && a.nodeID == b.nodeID && a.linkTarget == b.linkTarget
                    && a.writingMode == b.writingMode && a.alt == b.alt && a.isBackgroundPaint == b.isBackgroundPaint
                    && a.paintTransform == b.paintTransform && a.tiling == b.tiling
            default: return false
            }
        }
    }
}

/// Flattens a page's fragment tree (groups are recursive) into a flat draw list.
/// Coordinates are page canvas-local already.
public enum DisplayListBuilder {

    /// Builds a display list for one page. `sourceText` supplies the visible
    /// slices for text items (needed by the renderer / hit-testing).
    public static func build(for page: PageFragments, sourceText: String = "", themeTextColor: PlatformColor? = nil, oldThemeColor: PlatformColor? = nil) -> DisplayList {
        var items: [DisplayItem] = []
        collect(page.fragments, into: &items, sourceText: sourceText, pageRect: page.pageRect.rawValue)
        if let themeTextColor, let oldThemeColor {
            items = items.map { item in
                switch item {
                case .text(let text) where text.color == oldThemeColor
                    || text.textDecorations.contains(where: { $0.color == oldThemeColor })
                    || text.textEmphasis?.color == oldThemeColor:
                    // A decoration or emphasis mark in `currentColor` follows
                    // the theme with its text; one in a colour of its own keeps it.
                    var recolored = DisplayTextItem(sourceRange: text.sourceRange, nodeID: text.nodeID,
                        linkTarget: text.linkTarget, writingMode: text.writingMode, rect: text.rect,
                        baselineY: text.baselineY, font: text.font,
                        color: text.color == oldThemeColor ? themeTextColor : text.color, text: text.text,
                        ctLine: text.ctLine, sourceMapping: text.sourceMapping,
                        renderedTextOverride: text.renderedTextOverride)
                    recolored.isListCounter = text.isListCounter
                    recolored.isAddedContent = text.isAddedContent
                    recolored.combinedUpright = text.combinedUpright
                    recolored.textDecorations = text.textDecorations.map {
                        $0.color == oldThemeColor ? $0.recolored(themeTextColor) : $0
                    }
                    recolored.textEmphasis = text.textEmphasis.map {
                        $0.color == oldThemeColor ? $0.recolored(themeTextColor) : $0
                    }
                    return .text(recolored)
                case .fill(let fill) where fill.followsTextColor:
                    // A bullet's ink is its fill, a circle's its border; either
                    // follows the theme on the same condition as text.
                    func recolor(_ color: PlatformColor) -> PlatformColor { color == oldThemeColor ? themeTextColor : color }
                    func recolor(_ edge: BorderEdge) -> BorderEdge {
                        BorderEdge(width: edge.width, color: recolor(edge.color), style: edge.style)
                    }
                    var recolored = DisplayFillItem(rect: fill.rect, color: recolor(fill.color),
                        cornerRadius: fill.cornerRadius, borderTop: recolor(fill.borderTop),
                        borderBottom: recolor(fill.borderBottom), borderLeft: recolor(fill.borderLeft),
                        borderRight: recolor(fill.borderRight), nodeID: fill.nodeID, writingMode: fill.writingMode,
                        fragmentPosition: fill.fragmentPosition, isBackgroundPaint: fill.isBackgroundPaint,
                        followsTextColor: true)
                    recolored.backgroundImage = fill.backgroundImage
                    recolored.backgroundTiling = fill.backgroundTiling
                    recolored.paintTransform = fill.paintTransform
                    recolored.hostDecoration = fill.hostDecoration
                    return .fill(recolored)
                default:
                    return item
                }
            }
        }
        return DisplayList(items: items)
    }

    private static func collect(_ fragments: [Fragment], into items: inout [DisplayItem], sourceText: String,
                                pageRect: CGRect) {
        for fragment in fragments {
            switch fragment {
            case .text(let t):
                let visible = t.renderedTextOverride ?? slice(sourceText, range: t.sourceRange)
                var item = DisplayTextItem(
                    sourceRange: t.sourceRange,
                    nodeID: t.nodeID,
                    linkTarget: t.linkTarget,
                    writingMode: t.writingMode,
                    rect: t.rect,
                    baselineY: t.baselineY,
                    font: t.font,
                    color: t.color,
                    text: visible,
                    ctLine: t.ctLine,
                    sourceMapping: t.sourceMapping,
                    renderedTextOverride: t.renderedTextOverride
                )
                item.paintTransform = t.paintTransform
                item.isListCounter = t.isListCounter
                item.isAddedContent = t.isAddedContent
                item.combinedUpright = t.combinedUpright
                item.textDecorations = t.textDecorations
                item.textEmphasis = t.textEmphasis
                items.append(.text(item))
            case .fill(let f):
                var item = DisplayFillItem(
                    rect: f.rect, color: f.color, cornerRadius: f.cornerRadius,
                    borderTop: f.borderTop, borderBottom: f.borderBottom,
                    borderLeft: f.borderLeft, borderRight: f.borderRight,
                    nodeID: f.nodeID, writingMode: f.writingMode,
                    fragmentPosition: f.fragmentPosition,
                    isBackgroundPaint: f.isBackgroundPaint,
                    followsTextColor: f.followsTextColor
                )
                item.paintTransform = f.paintTransform
                item.hostDecoration = f.hostDecoration
                if let layer = f.backgroundLayer {
                    func width(_ edge: BorderEdge) -> CGFloat { edge.isVisible ? edge.width : 0 }
                    let rect = f.rect.rawValue
                    let padding = f.backgroundArea?.rawValue ?? CGRect(
                        x: rect.minX + width(f.borderLeft), y: rect.minY + width(f.borderTop),
                        width: rect.width - width(f.borderLeft) - width(f.borderRight),
                        height: rect.height - width(f.borderTop) - width(f.borderBottom))
                    item.backgroundTiling = layer.tiling(paddingBox: padding, clip: rect, page: pageRect)
                    item.backgroundImage = item.backgroundTiling == nil ? nil : layer.image
                }
                items.append(.fill(item))
            case .image(let i):
                var item = DisplayImageItem(
                    source: i.source, image: i.image, sourceRange: i.sourceRange,
                    nodeID: i.nodeID, linkTarget: i.linkTarget,
                    writingMode: i.writingMode, rect: i.rect, alt: i.alt,
                    isBackgroundPaint: i.isBackgroundPaint
                )
                item.paintTransform = i.paintTransform
                item.tiling = i.tiling
                items.append(.image(item))
            case .group(let children):
                collect(children, into: &items, sourceText: sourceText, pageRect: pageRect)
            }
        }
    }

    private static func slice(_ sourceText: String, range: NSRange) -> String {
        guard !sourceText.isEmpty, range.length > 0 else { return "" }
        let ns = sourceText as NSString
        guard range.location >= 0,
              range.location + range.length <= ns.length else { return "" }
        return ns.substring(with: range)
    }
}
