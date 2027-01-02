import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

public enum TextSourceMapping: Equatable {
    /// Source and shaped UTF-16 coordinates advance together within the line.
    case linear(shapedRange: NSRange)
    /// The rendered text has no source span of its own and maps to the entire
    /// owning range (horizontal Ruby annotation → Ruby base).
    case wholeRange
    /// One styled annotation slice, still mapped atomically to the owning base.
    case annotation(shapedRange: NSRange)
}

/// A paint-time 2D transform (CSS `transform`), applied at draw time only.
/// Layout, pagination and hit-testing all use the untransformed rects; only
/// drawing concatenates it. Carriers hold it in their own coordinate space:
/// steps in document coordinates, fragments/items in page-canvas coordinates.
public struct PaintTransform: Equatable, Sendable {
    public let matrix: CGAffineTransform

    public init(matrix: CGAffineTransform) {
        self.matrix = matrix
    }

    /// Rotate `degrees` about `center` — the shape CSS `rotate()` produces.
    public init(rotatingDegrees degrees: CGFloat, about center: CGPoint) {
        // CGAffineTransform.concatenating applies the RECEIVER first: the
        // pivot chain reads translate(-c) → rotate → translate(+c).
        matrix = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
    }

    /// The receiver applied first, then `other` — parent transforms compose
    /// outside their descendant's.
    public func concatenating(_ other: PaintTransform) -> PaintTransform {
        PaintTransform(matrix: matrix.concatenating(other.matrix))
    }

    /// The transform after the carrier moved by (dx, dy) in its own space —
    /// a change of basis, not a pre-multiplied translation: the rotated box
    /// lands exactly (dx, dy) away from where it was.
    public func offsetBy(dx: CGFloat, dy: CGFloat) -> PaintTransform {
        rebased(by: CGPoint(x: dx, y: dy))
    }

    /// The same transform expressed for a carrier translated by `t`
    /// (document → page-canvas coordinates).
    public func rebased(by t: CGPoint) -> PaintTransform {
        PaintTransform(
            matrix: CGAffineTransform(translationX: -t.x, y: -t.y)
                .concatenating(matrix)
                .concatenating(CGAffineTransform(translationX: t.x, y: t.y))
        )
    }

    public static func == (lhs: PaintTransform, rhs: PaintTransform) -> Bool {
        lhs.matrix == rhs.matrix
    }
}

/// Page-local fragment: `rect` is PAGE CANVAS-local (viewport coordinates,
/// origin = viewport top-left). Selection/annotation additionally keeps the
/// DOCUMENT-absolute rect so ranges stay meaningful across pages/relayouts.
public struct TextFragment {
    public let sourceRange: NSRange
    public let nodeID: Int
    public let linkTarget: String?
    public let writingMode: ReaderWritingMode
    /// Page canvas-local rect (Phase 2C contract: `PageLocalRect`).
    public let rect: PageLocalRect
    /// Document-absolute rect (for cross-page selection mapping).
    public let documentRect: DocumentRect
    public let baselineY: CGFloat
    public let font: PlatformFont
    public let color: PlatformColor
    /// The shaped line this fragment's run belongs to (full, untrimmed line
    /// range), for precise string-index → typographic-offset mapping.
    public let ctLine: CTLine?
    public let sourceMapping: TextSourceMapping
    public let renderedTextOverride: String?
    /// Authored 縦中横: horizontal text in one upright cell of a vertical line. The
    /// walker emits it in the line's canonical axes; `LogicalFlow.page` keeps it
    /// horizontal, centres it in the cell and gives it its column.
    var combinedUpright: CombinedUprightColumn? = nil
    var isCombinedUpright: Bool {
        get { combinedUpright != nil }
        set { combinedUpright = newValue ? (combinedUpright ?? .unplaced) : nil }
    }
    /// A list item's counter, outside or inside (`DisplayTextItem.isListMarker`).
    var isListCounter = false
    /// Text the client added (`BrowserTextSupplement`): it stands at its unit's end in the
    /// source, with no character of its own, as an added picture does (`BrowserAddedContent`).
    public internal(set) var isAddedContent = false
    var paintTransform: PaintTransform? = nil
    /// Relative to the baseline and the inline start, so moving the fragment
    /// moves them with it.
    var textDecorations: [TextDecorationPaint] = []
    /// Relative to the baseline, as `textDecorations`.
    var textEmphasis: TextEmphasisPaint? = nil

    public init(
        sourceRange: NSRange,
        nodeID: Int,
        linkTarget: String?,
        writingMode: ReaderWritingMode,
        rect: PageLocalRect,
        documentRect: DocumentRect,
        baselineY: CGFloat,
        font: PlatformFont,
        color: PlatformColor,
        ctLine: CTLine?,
        sourceMapping: TextSourceMapping? = nil,
        renderedTextOverride: String? = nil
    ) {
        self.sourceRange = sourceRange
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.writingMode = writingMode
        self.rect = rect
        self.documentRect = documentRect
        self.baselineY = baselineY
        self.font = font
        self.color = color
        self.ctLine = ctLine
        self.sourceMapping = sourceMapping ?? .linear(shapedRange: sourceRange)
        self.renderedTextOverride = renderedTextOverride
    }
}

/// Physical position of one fragment of a CSS border box under the engine's
/// `box-decoration-break: slice` policy.
public enum BlockDecorationFragmentPosition: Equatable {
    case single
    case first
    case middle
    case last
}

/// A filled/bordered box fragment in page canvas-local coordinates.
public struct FillFragment {
    public let rect: PageLocalRect
    public let documentRect: DocumentRect
    public let color: PlatformColor
    public let cornerRadius: CGFloat
    /// Full four-edge border (Phase 2C: dotted must render all four sides).
    public let borderTop: BorderEdge
    public let borderBottom: BorderEdge
    public let borderLeft: BorderEdge
    public let borderRight: BorderEdge
    public let nodeID: Int
    public let writingMode: ReaderWritingMode
    public let fragmentPosition: BlockDecorationFragmentPosition
    /// Walker-private identity used to replace a provisional fragment once the
    /// box end is known. It never participates in layout, paint, or hit-test.
    public let decorationID: Int
    /// A list marker's bullet, drawn in its list item's text color, or a box
    /// whose border is `currentColor`: a theme change that recolors text
    /// recolors it too (`DisplayListBuilder.build`).
    public let followsTextColor: Bool
    /// True for the injected page-canvas fill that carries the document's own
    /// `background-color`. Paired with the `isBackgroundPaint` image fragment:
    /// together they ARE the authored page surface, which a reader-chosen
    /// background image replaces outright (`CoreTextPageView` resolves the same
    /// precedence as `readerBackgroundImage ?? pageBackgroundImage`).
    public let isBackgroundPaint: Bool

    public init(
        rect: PageLocalRect,
        documentRect: DocumentRect,
        color: PlatformColor,
        cornerRadius: CGFloat,
        borderTop: BorderEdge,
        borderBottom: BorderEdge,
        borderLeft: BorderEdge,
        borderRight: BorderEdge,
        nodeID: Int,
        writingMode: ReaderWritingMode,
        fragmentPosition: BlockDecorationFragmentPosition = .single,
        decorationID: Int = -1,
        isBackgroundPaint: Bool = false,
        followsTextColor: Bool = false
    ) {
        self.rect = rect
        self.documentRect = documentRect
        self.color = color
        self.cornerRadius = cornerRadius
        self.borderTop = borderTop
        self.borderBottom = borderBottom
        self.borderLeft = borderLeft
        self.borderRight = borderRight
        self.nodeID = nodeID
        self.writingMode = writingMode
        self.fragmentPosition = fragmentPosition
        self.decorationID = decorationID
        self.isBackgroundPaint = isBackgroundPaint
        self.followsTextColor = followsTextColor
    }

    var paintTransform: PaintTransform? = nil
    /// The element's own background image, drawn over `color` and under the
    /// borders (`BoxBackgroundLayer`).
    var backgroundLayer: BoxBackgroundLayer? = nil
    /// Where `backgroundLayer` is positioned when that is not this fill's own
    /// padding box: the padding box of the whole box a page break sliced,
    /// running past the page edge. A sliced box keeps one background, cut at
    /// the break (`box-decoration-break: slice`, the initial value), instead
    /// of starting it again on every page.
    var backgroundArea: PageLocalRect? = nil
    /// What the client paints for the box (`BrowserHostDecoration`).
    public var hostDecoration: BrowserHostDecoration? = nil
}

public struct ImageFragment {
    public let source: String
    public let image: PlatformImage?
    public let sourceRange: NSRange
    public let nodeID: Int
    public let linkTarget: String?
    public let writingMode: ReaderWritingMode
    public let rect: PageLocalRect
    public let documentRect: DocumentRect
    public let alt: String?
    /// True for a CSS `background-image` painted across the page canvas.
    ///
    /// A CSS background is PAINT, not content: in a browser it has no element,
    /// so it never hit-tests, cannot be opened, and never swallows a click.
    /// The injected canvas fragment covers the whole page, so without this flag
    /// it captured every tap on the page — the reader's page-turn/menu zones
    /// stopped firing and tapping anywhere opened a full-screen preview of the
    /// wallpaper, while real `<img>` illustrations underneath became untappable.
    public let isBackgroundPaint: Bool

    public init(
        source: String,
        image: PlatformImage?,
        sourceRange: NSRange,
        nodeID: Int,
        linkTarget: String?,
        writingMode: ReaderWritingMode,
        rect: PageLocalRect,
        documentRect: DocumentRect,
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
        self.documentRect = documentRect
        self.alt = alt
        self.isBackgroundPaint = isBackgroundPaint
    }

    var paintTransform: PaintTransform? = nil
    /// A CSS background that repeats or is clipped: `rect` is its first tile.
    /// A picture whose `object-fit` is not `fill`: where it is painted inside
    /// `rect`, clipped to it (`ObjectFit.tiling`). nil draws the image once in `rect`.
    var tiling: BackgroundTiling? = nil
}

public indirect enum Fragment {
    case text(TextFragment)
    case fill(FillFragment)
    case image(ImageFragment)
    case group([Fragment])
}

public struct PageFragments {
    public init(index: Int, pageRect: PageLocalRect, fragments: [Fragment]) { self.index = index; self.pageRect = pageRect; self.fragments = fragments }
    public let index: Int
    /// The page canvas rect = the actual page viewport (Phase 2C).
    public let pageRect: PageLocalRect
    public let fragments: [Fragment]
}

/// Resumable page fragmentation. Walks the laid-out block tree with an
/// EXPLICIT stack (boxes + per-box child/line/run indices) so the walk can be
/// paused after every emitted fragment and resumed later — this is the single
/// source of truth for BOTH batch pagination (`fragment(box:pageSize:)`) and
/// incremental layout (`BrowserLayoutSession`): identical geometry by
/// construction.
///
/// Coordinate contract (Phase 2C):
/// - `Step` rects are DOCUMENT-absolute (relative to the root content origin).
/// - `place*` maps document → page canvas-local (subtract page block offset,
///   add `contentInsets`) so fragments land inside the real viewport.
/// - `PageFragments.pageRect` is the full viewport canvas, never the content
///   bounds — the canvas height never shrinks to the chapter's content height.
struct PageWalker {

    /// Document-space step emitted by `nextStep` (BEFORE paging).
    enum Step {
        case inlineLineStart(StepInlineLineStart)
        case monolith(StepMonolith)
        case fill(StepFill)
        case fillEnd(StepFillEnd)
        case text(StepText)
        case ruby(StepRuby)
        case image(StepImage)
    }

    struct StepInlineLineStart {
        let placementRect: DocumentRect
        let fills: [StepFill]
        /// The line box this step belongs to; see `lineSerialCounter`.
        var lineSerial: Int? = nil
    }

    /// A box that pagination keeps whole when it fits a page: a float (its
    /// margin box), or the line box holding an inline-block.
    struct StepMonolith {
        let marginRect: DocumentRect
        let nodeID: Int
        /// The line box's height when this is an inline-block's line: the page
        /// it leaves ends because its column is full, as when a text line moves.
        /// Nil for a float.
        var overflowLineHeight: CGFloat? = nil
        /// A float taller than a page; see `nextStep`.
        var isFloatTallerThanPage = false
        /// A float or a positioned box: out of the flow, it does not end the margin the flow
        /// walked before it (`placeMonolith`).
        var isOutOfFlow = false
        /// Such a float's first piece — its first line box or picture — ends here
        /// down the document. The float starts the next page when that piece does
        /// not fit on this one (`placeMonolith`).
        var leadingPieceEnd: CGFloat? = nil
    }

    struct StepText {
        let sourceRange: NSRange
        let nodeID: Int
        let linkTarget: String?
        let writingMode: ReaderWritingMode
        let rect: DocumentRect
        let baselineY: CGFloat
        let font: PlatformFont
        let color: PlatformColor
        let ctLine: CTLine?
        let sourceMapping: TextSourceMapping
        let renderedTextOverride: String?
        var isCombinedUpright = false
        var lineSerial: Int? = nil
        /// Rotation about the owning box's center, in DOCUMENT coordinates.
        var rotation: PaintTransform? = nil
        var textDecorations: [TextDecorationPaint] = []
        var textEmphasis: TextEmphasisPaint? = nil
        var isListCounter = false
        var isAddedText = false
    }

    struct StepRuby {
        let placementRect: DocumentRect
        let baseBaselineY: CGFloat
        let ruby: RubyBox
        let originX: CGFloat
        let writingMode: ReaderWritingMode
        var lineSerial: Int? = nil
        var rotation: PaintTransform? = nil
        /// The marks its base draws.
        var textEmphasis: TextEmphasisPaint? = nil
    }

    struct StepFill {
        let rect: DocumentRect
        let color: PlatformColor
        let cornerRadius: CGFloat
        let borderTop: BorderEdge
        let borderBottom: BorderEdge
        let borderLeft: BorderEdge
        let borderRight: BorderEdge
        let nodeID: Int
        let writingMode: ReaderWritingMode
        var rotation: PaintTransform? = nil
        /// Set inside an inline-block: its box belongs to the line it sits on.
        var lineSerial: Int? = nil
        /// A list marker's bullet, or a box with a `currentColor` border
        /// (`FillFragment.followsTextColor`).
        var followsTextColor = false
        /// The box's own background image (`FillFragment.backgroundLayer`).
        var backgroundLayer: BoxBackgroundLayer? = nil
        /// What the client paints for the box (`FillFragment.hostDecoration`).
        var hostDecoration: BrowserHostDecoration? = nil
        /// The box whose own fill this is, which its `StepFillEnd` ends. A paragraph the
        /// client split shares its node with its pieces, so the node alone would end the
        /// paragraph's background with its first piece.
        var owner: ObjectIdentifier? = nil
        /// Where the box's first line ends (`firstLineKeep`): a box whose first line does
        /// not fit under its top goes to the next page whole.
        var firstLineEnd: CGFloat? = nil
    }

    struct StepFillEnd {
        let nodeID: Int
        let originalEndY: CGFloat
        /// The box is absolutely positioned, or inside one: out of the flow the
        /// page cursor follows.
        var isOutOfFlow = false
        /// The box that ends (`StepFill.owner`).
        var owner: ObjectIdentifier? = nil
        /// The reader's paragraph spacing at the box's bottom (`trailingGap`), which a
        /// page break discards.
        var trailingGap: CGFloat = 0
    }

    struct StepImage {
        let source: String
        let image: PlatformImage?
        let sourceRange: NSRange
        let nodeID: Int
        let linkTarget: String?
        let writingMode: ReaderWritingMode
        let rect: DocumentRect
        let alt: String?
        /// Block extent of the image's line box below the image itself — the
        /// parent strut's descent (CSS 2.1 §10.8.1) plus any Reader line
        /// spacing. Zero for block images, and for an inline image that does
        /// not end its line, whose remaining runs still sit on this line.
        var trailingLineExtent: CGFloat = 0
        /// The line box an inline image sits on, or the block image's own line.
        var lineSerial: Int? = nil
        var rotation: PaintTransform? = nil
        /// How the picture fills its box: where `placeImage` paints it, and how a page fit
        /// may change the box.
        var objectFit: CSSObjectFit = .fill
    }

    private struct BoxFrame {
        let box: BlockBox
        let contentOrigin: CGPoint
        let borderX: CGFloat
        let borderY: CGFloat
        /// The composed transform of the nearest transformed ancestor chain,
        /// in DOCUMENT coordinates.
        let rotation: PaintTransform?
        var childIndex = 0
        var lineIndex = 0
        var runIndex = 0
        var inlineDecorationsEmitted = false
        /// The next of the current line's list markers to emit.
        var listMarkerIndex = 0
        var unanchoredListMarkerEmitted = false
        var fillsEmitted = false
        /// How many of a table cell's underlays (`BlockBox.tableUnderlays`) are out.
        var underlaysEmitted = 0
        var decorationStarted = false
        var decorationEndEmitted = false
        var imageEmitted = false
        var floatBoundaryEmitted = false
        var flexLineEmitted = false
        /// A box holding overflow (`BlockBox.holdsOverflow`) whose walk is gathered.
        var opensOverflow = false
        /// The root (html/body) frame. Its background belongs to the CANVAS,
        /// not to the box — see the paint guard in `nextStep`.
        var isRoot = false
        /// An inline-block's frame, until its line box has been offered to
        /// pagination as one piece.
        var pendingLineBox: DocumentRect? = nil
        /// Inside an inline-block, every line is part of the line the box sits
        /// on and shares its serial, so 底部對齊 moves the box as one line.
        var sharedLineSerial: Int? = nil
        /// Where its last in-flow child with an extent ended, and the reader's
        /// paragraph spacing at that child's bottom: the box inherits the gap
        /// when it ends there too, and the part a break discards with it.
        var lastChildGap: (end: CGFloat, gap: CGFloat, discardable: CGFloat)? = nil
        /// The part of the reader's paragraph spacing at its bottom that a break discards
        /// (`discardableGap`), decided once: the end of its background and the margin after
        /// it go by the same answer, though the walk may leave a float or a line beside
        /// others between the two.
        var settledGap: CGFloat? = nil
    }

    /// Page block extent in DOCUMENT space (the content flow page height).
    let pageHeight: CGFloat
    /// The fragmentainer has NO bottom: the whole chapter is one continuous
    /// flow (scroll mode).
    ///
    /// Not "a page tall enough to never break". A height large enough today is
    /// still a height, and the first chapter that exceeds it silently paginates
    /// — which is exactly how this went wrong: bounding the fragmentainer by the
    /// laid-out content height was short by the root's block-start margin, so
    /// the tail of every chapter wrapped back to the top. Scroll mode has no
    /// page, so the paging rules are SKIPPED rather than given a number.
    let isContinuous: Bool
    /// The page canvas rect (full viewport).
    let pageRect: PageLocalRect
    /// Reader page margins: content sits inside these within the canvas.
    let contentInsets: PlatformEdgeInsets
    let writingMode: ReaderWritingMode
    private var stack: [BoxFrame] = []
    private(set) var currentIndex = 0
    private(set) var currentPage: [Fragment] = []
    private(set) var completedPages: [PageFragments] = []
    /// Pages completed but not yet returned by `layoutNextPage()`: one step can
    /// carry the walk over several pages (a box of fixed height with nothing in
    /// it, a margin taller than a page), and each of them is still a page.
    private var undeliveredPages: [PageFragments] = []
    /// The next of `undeliveredPages` to return: a box can carry the walk over
    /// a hundred thousand pages, and taking each from the front would move the
    /// rest every time.
    private var undeliveredHead = 0
    /// Accumulated block-axis displacement for content not yet placed.
    ///
    /// Pagination relocates a fragment that would straddle a page boundary to
    /// the next page top, and scales a replaced element that exceeds a whole
    /// page. Both change how much block space the fragment actually consumes,
    /// so everything AFTER it in document order must move by the same amount —
    /// otherwise the relocated fragment paints over its own following content
    /// (a 627.2pt gallery image landing on the caption of its own cell) or
    /// leaves a blank page behind (flow reserved 627.2pt, page consumed 400pt).
    /// One shift for every step kind: never a per-kind nudge.
    private var flowShift: CGFloat = 0

    /// Decorations stay active until their owning box exits. Content may add a
    /// pagination displacement after the box start, so the final block-end is
    /// only known at that exit. Earlier pages can still be finalized safely:
    /// an active slice always reaches that fragmentainer's block-end.
    private struct ActiveDecoration {
        let id: Int
        let step: StepFill
        let startY: CGFloat
    }
    private var activeDecorations: [ActiveDecoration] = []
    private var nextDecorationID = 0

    /// How the in-progress fragmentainer was entered — the input to the CSS
    /// Fragmentation §4.2 margin rule.
    ///
    /// - `flowStart`: the first page. Not a break, so its leading margin is
    ///   retained (a body `margin-top` still shows above the first line).
    /// - `flowStartWithoutLeadingMargin`: the first page, walked again because
    ///   the margins before its first content left it with nothing on it
    ///   (`layoutNextPage`). They are discarded, as after an unforced break.
    /// - `unforcedBreak`: pagination ran out of room. The block-start margin
    ///   adjoining the break is discarded.
    /// - `forcedBreak`: an author break (`break-before`, `break-after` and their
    ///   CSS 2.1 spellings). The margin AFTER the break is retained, while the
    ///   content it goes before still starts on the page.
    ///
    /// Produced by `breakPage(before:)`, where the host honours them
    /// (`honorsPageBreaks`).
    private enum FragmentainerEntry {
        case flowStart
        case flowStartWithoutLeadingMargin
        case unforcedBreak
        case forcedBreak
    }
    private var pageEntry: FragmentainerEntry

    /// `BrowserLayoutConfig.honorsPageBreaks`; false in a scroll column.
    let honorsPageBreaks: Bool
    /// An author page break before the box last entered (`break-before: page`, or the box
    /// before it `break-after: page`): where the box's margin box starts, in walker document
    /// coordinates (before `flowShift`). Taken by the next step placed that is not a box's end
    /// (`place`), so a break with nothing after it ends no page.
    private var pendingForcedBreak: CGFloat?
    /// An author page break before a box entered while the walk was gathered (`nextStep`),
    /// and the walk (`stepBudget`) that entered it. Taken only if that walk's step ends the
    /// gathering: the box starts below what was gathered, as after a tall float or a box's
    /// overflow. A box beside them or inside them breaks no page.
    private var gatheredForcedBreak: (top: CGFloat, walk: Int)?
    /// The walk that gave the last step gathered.
    private var lastGatheredWalk = 0
    /// Whether the gathering ended on a step below what it gathered, not at the walk's end.
    private var gatheringLeftItsBoxes = false
    /// The break the last of the gathered steps takes when it is placed.
    private var forcedBreakBeforeLastGathered: CGFloat?

    /// 底部對齊 (legado `textBottomJustify`): when a page ends because the next
    /// text line no longer fits, the leftover space below its last line is spread
    /// evenly over its line gaps so the last line sits on the content bottom.
    let bottomJustify: Bool
    /// Identity of every line box (and every block image, which stands alone in
    /// the flow) in walk order. Fragments carry it so a finished page can be
    /// regrouped into its lines: runs of one line are separate fragments.
    private var lineSerialCounter = 0
    private var currentLineSerial = 0
    private var blockImageLineSerials: Set<Int> = []
    /// `currentPage[i]`'s line, or nil for a block decoration, which spans lines.
    private var currentPageLineSerials: [Int?] = []

    /// The margins walked since the last placed step: the block-start margin of
    /// each box entered and the block-end margin of each box ended, seeded with
    /// the root's own (collapsed) block-start margin. The most a break can
    /// discard; `adjoiningExtents` says how much of it lies on the new page.
    ///
    /// Both sides count: a page after a break began with the gap the previous
    /// box left under itself when only the next box's block-start margin was
    /// discarded (a paragraph styled `margin: 0 0 1em`, or yesteryear's
    /// `hr.transition`, whose margin went unseen only while the hr drew
    /// nothing). Collapsed margins are counted more than once, so this can
    /// exceed the gap; the extents bound the discard to the gap itself.
    private var adjoiningMargin: CGFloat
    /// What lies between the margins walked since the last placed step, in
    /// document order and walker document coordinates (before `flowShift`): the
    /// block-start border and padding of each box entered, and the whole extent
    /// of each box ended. A break discards only the margin between the page top
    /// and the first of them that reaches onto the page; margins on the far side
    /// of a border, padding or box are not the break's. Paged walks only.
    private var adjoiningExtents: [(start: CGFloat, end: CGFloat)] = []
    /// The margin walked before each absolutely positioned box being walked, set aside
    /// until it ends: out of the flow, its content neither discards nor forgets the margin
    /// the flow's next content adjoins. Discarded at the box's label, the margin under the
    /// paragraph before it lifted the label off its place; forgotten there, a break that
    /// margin crossed no longer discarded it.
    private var marginsBesidePositioned: [(margin: CGFloat, extents: [(start: CGFloat, end: CGFloat)])] = []
    /// Defensive step budget: a corrupted box tree must never hang pagination
    /// forever. Each `nextStep` consumes one; exceeding the budget throws.
    private var stepBudget = 0
    /// While the walk is inside a flex line of several items taller than a
    /// page: the container's depth in `stack`, and the index of its first
    /// child after the line. See `nextStep`.
    private var sideBySide: (depth: Int, endChild: Int)? = nil
    private var sideBySideSteps: [Step] = []
    /// While the walk is beside a float taller than a page. See `nextStep`.
    private var besideFloat: BesideFloat? = nil
    /// The lowest end of content that runs past a box held shorter than it
    /// (`BlockBox.overflowBlockEnd`), while the walk over what it overlaps is gathered
    /// (`nextStep`).
    private var overflowEnd: CGFloat? = nil
    /// How many boxes holding overflow are on the stack while it is gathered: the walk
    /// leaves them before a step below the content's end ends the gathering (a filled
    /// paragraph inside ends exactly there).
    private var overflowOpen = 0
    private struct BesideFloat {
        /// The float being walked, until the walk leaves it. Floats do not nest
        /// (`BrowserLayoutCapabilityScanner`), so there is one at a time.
        var inside: ObjectIdentifier?
        /// The lowest bottom edge of the margin boxes of the floats met so far.
        var bottom: CGFloat
    }
    static let maxWalkerSteps = 2_000_000

    /// The root box, kept so the first page can be walked again without its leading
    /// margin (`layoutNextPage`).
    private let rootBox: BlockBox
    private let keepsLeadingMargin: Bool

    /// - Parameter keepsLeadingMargin: false for the walk `layoutNextPage` starts when the
    ///   margins before the first content left the first page with nothing on it.
    init(
        box: BlockBox,
        pageSize: CGSize,
        writingMode: ReaderWritingMode = .horizontal,
        contentInsets: PlatformEdgeInsets = .zero,
        isContinuous: Bool = false,
        bottomJustify: Bool = false,
        honorsPageBreaks: Bool = false,
        keepsLeadingMargin: Bool = true
    ) {
        // Phase 2C: the canvas is the actual page viewport, not the content
        // bounds. pageHeight (the paging stride in document space) is the
        // content flow height inside the canvas.
        self.rootBox = box
        self.keepsLeadingMargin = keepsLeadingMargin
        self.pageEntry = keepsLeadingMargin ? .flowStart : .flowStartWithoutLeadingMargin
        self.isContinuous = isContinuous
        // A scroll column has no page bottom. The paged callers walk in logical
        // coordinates, so they decide the writing mode (`BrowserLayoutConfig`).
        self.bottomJustify = bottomJustify && !isContinuous
        self.honorsPageBreaks = honorsPageBreaks && !isContinuous
        self.pageHeight = max(1, pageSize.height - contentInsets.top - contentInsets.bottom)
        self.pageRect = PageLocalRect(rawValue: CGRect(origin: .zero, size: pageSize))
        self.contentInsets = contentInsets
        self.writingMode = writingMode
        // The root box's own block-start margin (which carries any folded
        // first-child margin from `BlockLayout` margin collapsing) pushes its
        // content down — the root frame origin is fixed at (0,0).
        let rootBlockStartInset: CGFloat
        switch writingMode {
        case .horizontal: rootBlockStartInset = box.margins.top
        case .verticalRTL: rootBlockStartInset = box.margins.right
        }
        // The root's block-start margin is the margin adjoining the first
        // content; page 0 is `flowStart`, so it is retained there.
        self.adjoiningMargin = rootBlockStartInset
        // `BlockLayout` resolves the root content width after subtracting its
        // physical left/right margin, border and padding. Fragmentation must
        // place that already-resolved content box at the matching physical
        // inline origin; starting it at x=0 moved every left-side root inset
        // to the right edge instead. Reader contentInsets are added later by
        // `canvasRect`, so authored body geometry remains inside (and does not
        // replace) the reader's symmetric page viewport policy.
        let rootContentOriginX: CGFloat
        switch writingMode {
        case .horizontal:
            rootContentOriginX = box.margins.left + box.borders.left + box.padding.left
        case .verticalRTL:
            // Vertical root inline geometry is outside this horizontal
            // correctness phase; preserve its established coordinate contract.
            rootContentOriginX = 0
        }
        var rootFrame = Self.makeFrame(
            box,
            contentOrigin: CGPoint(x: rootContentOriginX, y: rootBlockStartInset)
        )
        rootFrame.isRoot = true
        self.stack = [rootFrame]
    }

    /// Maps a document-absolute rect to page canvas-local coordinates for page
    /// `pageIndex`: subtract the page block offset, add the content insets so
    /// content lands inside the viewport margins.
    /// `style`'s own background image. A continuous walk has no screen to fix
    /// a `fixed` layer to when its display list is made, so the layer is placed
    /// against its own box there, as `scroll` places it.
    private func backgroundLayer(for style: ComputedStyle) -> BoxBackgroundLayer? {
        guard var layer = BoxBackgroundLayer(style: style) else { return nil }
        if isContinuous { layer.style.attachment = .scroll }
        return layer
    }

    func canvasRect(forDocument doc: DocumentRect, pageIndex: Int) -> PageLocalRect {
        PageLocalRect(rawValue: CGRect(
            x: doc.minX + contentInsets.left,
            y: doc.minY - CGFloat(pageIndex) * pageHeight + contentInsets.top,
            width: doc.width,
            height: doc.height
        ))
    }

    /// Emits the next fragment step in document order, or nil when the walk
    /// is exhausted.
    /// The next step in the order it is placed. That is the order the boxes
    /// are walked in, except where boxes taller than a page sit side by side,
    /// each running over the same pages, while pages are only ever filled
    /// forwards:
    /// - the items of a flex line, or the cells of a table row. Walked one item
    ///   after another, the second item's lines met a walker already on the
    ///   first item's last page and were put above its top edge.
    /// - a float and what flows beside it. The float is walked first, so the
    ///   text beside it met a walker already on the float's last page in the
    ///   same way: a figure floated beside the text, its picture fitted to a
    ///   page and a caption under it, on any short page — an iPhone held
    ///   sideways. Beside a float the walk is gathered until it has left the
    ///   float and reached a step that starts below the float's margin box.
    /// - a box held shorter than its content by a `height` or `max-height`, and what
    ///   follows it. The content runs on past the box and what follows starts at the
    ///   box's end, under that content, as WebKit draws it. Walked in order, what
    ///   followed met a walker already on the page the content ran on to, and was put
    ///   above its top edge, out of sight. The walk is gathered until a step starts
    ///   below the content's end.
    /// The gathered steps are placed from the top down, each line box's steps
    /// together.
    mutating func nextStep() -> Step? {
        // Held in reverse: the next step is the last.
        if let next = sideBySideSteps.popLast() {
            if sideBySideSteps.isEmpty, let top = forcedBreakBeforeLastGathered {
                forcedBreakBeforeLastGathered = nil
                if pendingForcedBreak == nil { pendingForcedBreak = top }
            }
            return next
        }
        let step = walkToNextStep()
        guard sideBySide != nil || besideFloat != nil || overflowEnd != nil else { return step }
        var gathered = step.map { [$0] } ?? []
        lastGatheredWalk = stepBudget
        gatheringLeftItsBoxes = false
        var sortTops: [Int: CGFloat] = [:]
        if overflowEnd != nil {
            gatherOverflow(into: &gathered)
        } else if besideFloat != nil {
            sortTops = gatherBesideFloat(into: &gathered)
        } else {
            while sideBySide != nil, let next = walkToNextStep() { gathered.append(next) }
        }
        var lineTops: [Int: CGFloat] = [:]
        let keyed = gathered.enumerated().map { index, step -> (top: CGFloat, index: Int, step: Step) in
            var top = sortTops[index] ?? step.blockStart
            if let serial = step.lineSerial {
                if let known = lineTops[serial] { top = known } else { lineTops[serial] = top }
            }
            return (top, index, step)
        }
        let sorted = keyed.sorted { $0.top != $1.top ? $0.top < $1.top : $0.index < $1.index }
        if let noted = gatheredForcedBreak {
            gatheredForcedBreak = nil
            if gatheringLeftItsBoxes, noted.walk == lastGatheredWalk, sorted.last?.index == gathered.count - 1 {
                forcedBreakBeforeLastGathered = noted.top
            }
        }
        sideBySideSteps = sorted.reversed().map(\.step)
        return nextStep()
    }

    /// Gathers the walk beside a float taller than a page (see `nextStep`), and
    /// records on each such float where its first piece ends (`placeMonolith`).
    /// The step that ends the gathering is gathered too: it starts below every
    /// float met, so it is placed after them.
    ///
    /// Returns, by gathered index, the tops to sort some steps by: a float's steps
    /// up to its first piece sort at the float's top. The text beside a float
    /// starts at that top, and the float's first piece a margin or a padding
    /// lower; sorted by their own tops, a line of that text was placed before a
    /// picture that then moved to the next page, and stayed behind on its own.
    private mutating func gatherBesideFloat(into gathered: inout [Step]) -> [Int: CGFloat] {
        var sortTops: [Int: CGFloat] = [:]
        var floatAwaitingPiece = gathered.indices.last
        while let next = walkToNextStep() {
            if let index = floatAwaitingPiece, besideFloat?.inside != nil, let end = next.pieceEnd,
               case .monolith(var float) = gathered[index] {
                float.leadingPieceEnd = end
                gathered[index] = .monolith(float)
                floatAwaitingPiece = nil
                // `next` is appended at `gathered.count`.
                for start in (index + 1)...gathered.count { sortTops[start] = float.marginRect.minY }
            }
            if case .monolith(let marker) = next, marker.isFloatTallerThanPage {
                floatAwaitingPiece = gathered.count
            }
            gathered.append(next)
            lastGatheredWalk = stepBudget
            if let float = besideFloat, float.inside == nil, next.blockStart >= float.bottom - 0.001 {
                gatheringLeftItsBoxes = true
                break
            }
        }
        besideFloat = nil
        return sortTops
    }

    /// Gathers the walk over content that runs past a box held shorter than it, and
    /// what that content overlaps, until the walk has left every such box and a step
    /// starts below the content's end (see `nextStep`). Boxes side by side that it
    /// meets — a float or a flex line or table row taller than a page — are gathered
    /// whole with it; their steps are placed by their own tops.
    private mutating func gatherOverflow(into gathered: inout [Step]) {
        while true {
            if sideBySide == nil, besideFloat == nil, overflowOpen == 0, let end = overflowEnd,
               let last = gathered.last, last.blockStart >= end - 0.001 {
                gatheringLeftItsBoxes = true
                break
            }
            let wasSideBySide = sideBySide != nil
            guard let next = walkToNextStep() else {
                // The end of a line side by side, or of the walk.
                if wasSideBySide, sideBySide == nil { continue }
                break
            }
            gathered.append(next)
            lastGatheredWalk = stepBudget
            if let float = besideFloat, float.inside == nil, next.blockStart >= float.bottom - 0.001 {
                besideFloat = nil
            }
        }
        overflowEnd = nil
    }

    /// Whether a step gathered but not yet placed (`nextStep`) draws source at or
    /// before `offset`: a page drawing text from further on may come before pages
    /// holding it.
    func holdsPendingSource(atOrBefore offset: Int) -> Bool {
        sideBySideSteps.contains { step in
            switch step {
            case .text(let text): return text.sourceRange.location <= offset
            case .image(let image): return image.sourceRange.location <= offset
            default: return false
            }
        }
    }

    private mutating func walkToNextStep() -> Step? {
        stepBudget += 1
        if stepBudget > Self.maxWalkerSteps {
            assertionFailure("PageWalker exceeded step budget \(Self.maxWalkerSteps) — corrupted box tree?")
            return nil
        }
        #if DEBUG
        if stepBudget % 100_000 == 0 {
            BrowserLayoutDeviceDiagnostic.summary("🔬 BROWSER_DEVICE walkerProgress steps=\(stepBudget) stack=\(stack.count) page=\(currentIndex) fragments=\(currentPage.count) topTag=\(stack.last?.box.debugTag ?? "-")")
        }
        #endif
        while !stack.isEmpty {
            let index = stack.count - 1
            if let line = sideBySide, index == line.depth, stack[index].childIndex >= line.endChild {
                // The line's last item is walked: what was gathered is placed
                // before the walk goes on.
                sideBySide = nil
                return nil
            }
            if stack[index].box.isOutOfFlow, !stack[index].floatBoundaryEmitted {
                stack[index].floatBoundaryEmitted = true
                let frame = stack[index]
                let borderRect = CGRect(
                    x: frame.borderX,
                    y: frame.borderY,
                    width: frame.box.frame.width,
                    height: frame.box.frame.height
                )
                var marker = StepMonolith(
                    marginRect: DocumentRect(rawValue: CGRect(
                        x: borderRect.minX - frame.box.margins.left,
                        y: borderRect.minY - frame.box.margins.top,
                        width: borderRect.width + frame.box.margins.horizontal,
                        height: borderRect.height + frame.box.margins.vertical
                    )),
                    nodeID: frame.box.debugNodeID,
                    isOutOfFlow: true
                )
                if !isContinuous, frame.box.isFloated, sideBySide == nil,
                   marker.marginRect.height > pageHeight + 0.001 {
                    marker.isFloatTallerThanPage = true
                    besideFloat = BesideFloat(
                        inside: ObjectIdentifier(frame.box),
                        bottom: max(besideFloat?.bottom ?? -.infinity, marker.marginRect.maxY)
                    )
                }
                return .monolith(marker)
            }
            if let line = stack[index].box.flexItem?.lineRect, !stack[index].flexLineEmitted {
                // The first item of a flex line of several: they sit side by
                // side, so the line goes to the next page whole when it fits one.
                stack[index].flexLineEmitted = true
                let frame = stack[index]
                if !isContinuous, line.height > pageHeight, sideBySide == nil, besideFloat == nil, index > 0 {
                    // The parent's `childIndex` is already past this item.
                    sideBySide = (index - 1, stack[index - 1].childIndex - 1 + (frame.box.flexItem?.lineItemCount ?? 1))
                }
                return .monolith(StepMonolith(
                    marginRect: DocumentRect(rawValue: CGRect(
                        x: frame.borderX - frame.box.frame.minX + line.minX,
                        y: frame.borderY - frame.box.frame.minY + line.minY,
                        width: line.width, height: line.height)),
                    nodeID: frame.box.debugNodeID
                ))
            }
            if !isContinuous, !stack[index].flexLineEmitted,
               stack[index].box.isRowOfSeveralCells || stack[index].box.tableBandRows > 1 {
                // A table row's cells sit side by side too: the row goes to
                // the next page whole when it fits one, and a taller one is
                // placed from its top down (`nextStep`). Walked cell after
                // cell, the second cell of a row that crossed a page break was
                // put above the top edge of the page the first had reached.
                // Rows tied by a cell spanning them are one band: the spanning
                // cell sits beside the later rows' cells.
                stack[index].flexLineEmitted = true
                let frame = stack[index]
                let bandRows = frame.box.tableBandRows
                let height = bandRows > 1 ? frame.box.tableBandHeight : frame.box.frame.height
                if height > pageHeight, sideBySide == nil, besideFloat == nil {
                    if bandRows > 1, index > 0 {
                        // The parent's `childIndex` is already past this row.
                        sideBySide = (index - 1, stack[index - 1].childIndex - 1 + bandRows)
                    } else {
                        sideBySide = (index, frame.box.children.count)
                    }
                }
                return .monolith(StepMonolith(
                    marginRect: DocumentRect(rawValue: CGRect(
                        x: frame.borderX, y: frame.borderY,
                        width: frame.box.frame.width, height: height)),
                    nodeID: frame.box.debugNodeID
                ))
            }
            if let lineBox = stack[index].pendingLineBox {
                stack[index].pendingLineBox = nil
                return .monolith(StepMonolith(marginRect: lineBox, nodeID: stack[index].box.debugNodeID,
                                              overflowLineHeight: lineBox.height))
            }
            if stack[index].underlaysEmitted < stack[index].box.tableUnderlays.count {
                // A column's and its group's backgrounds, under the cell's own.
                let frame = stack[index]
                let style = frame.box.tableUnderlays[frame.underlaysEmitted]
                stack[index].underlaysEmitted += 1
                stack[index].decorationStarted = true
                return .fill(StepFill(
                    rect: DocumentRect(rawValue: CGRect(
                        x: frame.borderX, y: frame.borderY,
                        width: frame.box.frame.width, height: frame.box.frame.height)),
                    color: style.backgroundColor ?? .clear,
                    cornerRadius: 0,
                    borderTop: .zero, borderBottom: .zero, borderLeft: .zero, borderRight: .zero,
                    nodeID: frame.box.debugNodeID,
                    writingMode: writingMode,
                    rotation: frame.rotation,
                    lineSerial: frame.sharedLineSerial,
                    backgroundLayer: backgroundLayer(for: style),
                    owner: ObjectIdentifier(frame.box)
                ))
            }
            if !stack[index].fillsEmitted {
                stack[index].fillsEmitted = true
                let frame = stack[index]
                let boxRect = DocumentRect(rawValue: CGRect(
                    x: frame.borderX, y: frame.borderY,
                    width: frame.box.frame.width, height: frame.box.frame.height
                ))
                // CSS Backgrounds §2.11.2: the ROOT element's background is
                // propagated to the canvas and the root box does NOT paint it
                // again. `BrowserLayoutDocument.bodyBackground` already hoists
                // body's colour + image to the page canvas, UNDER the wallpaper.
                // Painting it here too laid an OPAQUE `background-color: #fff`
                // band back over that wallpaper — the content-column-wide white
                // stripe across title pages, sized to the body's
                // content box (which is why the correctly centred 15em dotted
                // frame sat inside a much wider white plate).
                //
                // Root BORDERS are not propagated, so those still paint below.
                // In a collapsed table a cell paints the grid edges it owns and
                // the table, rows and row groups paint none (`CollapsedTableBorders`).
                let edges: CollapsedTableBorders.Painted
                if let collapsed = frame.box.collapsedBorders {
                    edges = collapsed
                } else {
                    let style = frame.box.style, widths = frame.box.borders
                    edges = CollapsedTableBorders.Painted(
                        top: Self.edge(widths.top, style.borderTopStyle, style.borderTopColor, currentColor: style.color),
                        right: Self.edge(widths.right, style.borderRightStyle, style.borderRightColor, currentColor: style.color),
                        bottom: Self.edge(widths.bottom, style.borderBottomStyle, style.borderBottomColor, currentColor: style.color),
                        left: Self.edge(widths.left, style.borderLeftStyle, style.borderLeftColor, currentColor: style.color))
                }
                let paintsOwnBackground = !frame.isRoot || RootElementBox.bodyPaintsBackground(frame.box)
                let backgroundLayer = paintsOwnBackground ? backgroundLayer(for: frame.box.style) : nil
                let color = paintsOwnBackground ? frame.box.style.backgroundColor : nil
                let keep = firstLineKeep(at: index)
                // A box the client paints has its fill whether or not it has a background.
                if color != nil || backgroundLayer != nil || frame.box.hostDecoration != nil {
                    stack[index].decorationStarted = true
                    return .fill(StepFill(
                        rect: boxRect,
                        color: color ?? .clear,
                        cornerRadius: frame.box.style.borderRadius,
                        borderTop: edges.top, borderBottom: edges.bottom,
                        borderLeft: edges.left, borderRight: edges.right,
                        nodeID: frame.box.debugNodeID,
                        writingMode: writingMode,
                        rotation: frame.rotation,
                        lineSerial: frame.sharedLineSerial,
                        followsTextColor: Self.bordersFollowTextColor(frame.box.style, widths: frame.box.borders),
                        backgroundLayer: backgroundLayer,
                        hostDecoration: frame.box.hostDecoration,
                        owner: ObjectIdentifier(frame.box),
                        firstLineEnd: keep
                    ))
                }
                // A box with a border but no background still emits its full
                // bordered rect.
                let hasAnyBorder = edges.top.isVisible || edges.bottom.isVisible
                    || edges.left.isVisible || edges.right.isVisible
                if hasAnyBorder {
                    stack[index].decorationStarted = true
                    return .fill(StepFill(
                        rect: boxRect,
                        color: .clear,
                        cornerRadius: frame.box.style.borderRadius,
                        borderTop: edges.top, borderBottom: edges.bottom,
                        borderLeft: edges.left, borderRight: edges.right,
                        nodeID: frame.box.debugNodeID,
                        writingMode: writingMode,
                        rotation: frame.rotation,
                        lineSerial: frame.sharedLineSerial,
                        followsTextColor: Self.bordersFollowTextColor(frame.box.style, widths: frame.box.borders),
                        owner: ObjectIdentifier(frame.box),
                        firstLineEnd: keep
                    ))
                }
                continue
            }
            if let marker = stack[index].box.unanchoredListMarker, !stack[index].unanchoredListMarkerEmitted {
                // No line takes this item's marker: it sits on a line of its own
                // at the top of the item's content, which an empty item makes
                // room for (BlockLayout) and an item starting with a block image
                // does not (measured).
                stack[index].unanchoredListMarkerEmitted = true
                let frame = stack[index]
                let serial: Int
                if let shared = frame.sharedLineSerial {
                    serial = shared
                } else {
                    lineSerialCounter += 1
                    serial = lineSerialCounter
                }
                let top = frame.contentOrigin.y
                let line = marker.ownLine
                return listMarkerStep(
                    marker, borderStart: Self.markerEdge(frame, floatShift: 0),
                    rightToLeft: frame.box.styleIsRightToLeft,
                    lineBox: CGRect(x: frame.contentOrigin.x, y: top,
                                    width: frame.box.contentSize.width, height: line.above + line.below),
                    baseline: top + line.above, sourceLocation: marker.sourceLocation,
                    lineSerial: serial, rotation: frame.rotation)
            }
            if stack[index].childIndex < stack[index].box.children.count {
                let child = stack[index].box.children[stack[index].childIndex]
                stack[index].childIndex += 1
                let parent = stack[index]
                let childOrigin = CGPoint(
                    x: parent.contentOrigin.x + child.frame.minX + child.borders.left + child.padding.left,
                    y: parent.contentOrigin.y + child.frame.minY + child.borders.top + child.padding.top
                )
                // Entering a box contributes its block-start margin to the
                // margin adjoining the next content. Reset by `place`, so this
                // only ever accumulates across boxes entered back-to-back with
                // nothing emitted between them.
                var childFrame = Self.makeFrame(child, contentOrigin: childOrigin, parentRotation: parent.rotation)
                if child.isAbsolutelyPositioned {
                    marginsBesidePositioned.append((adjoiningMargin, adjoiningExtents))
                    forgetAdjoiningMargin()
                } else {
                    adjoiningMargin += LogicalGeometry.blockStart(edge: child.margins, mode: writingMode)
                    let opening = LogicalGeometry.blockStart(edge: child.borders, mode: writingMode)
                        + LogicalGeometry.blockStart(edge: child.padding, mode: writingMode)
                    if !isContinuous, opening > 0 {
                        adjoiningExtents.append((childFrame.borderY, childFrame.borderY + opening))
                    }
                }
                childFrame.sharedLineSerial = parent.sharedLineSerial
                if honorsPageBreaks { noteForcedBreak(before: child, at: childFrame) }
                if !isContinuous, !child.isAbsolutelyPositioned, child.holdsOverflow, let end = child.overflowBlockEnd,
                   overflowEnd != nil || (sideBySide == nil && besideFloat == nil) {
                    overflowEnd = max(overflowEnd ?? -.infinity, childFrame.borderY + end)
                    overflowOpen += 1
                    childFrame.opensOverflow = true
                }
                stack.append(childFrame)
                continue
            }
            if let attachment = stack[index].box.imageAttachment,
               !stack[index].imageEmitted {
                stack[index].imageEmitted = true
                let serial: Int
                if let shared = stack[index].sharedLineSerial {
                    serial = shared
                } else {
                    lineSerialCounter += 1
                    serial = lineSerialCounter
                    blockImageLineSerials.insert(serial)
                }
                let frame = stack[index]
                let rect = DocumentRect(rawValue: CGRect(
                    x: frame.contentOrigin.x,
                    y: frame.contentOrigin.y,
                    width: attachment.usedSize.width,
                    height: attachment.usedSize.height
                ))
                return .image(StepImage(
                    source: attachment.source,
                    image: attachment.image,
                    // Its character in the source, as an inline image's run carries. A fixed
                    // 0 put every block image at the chapter's start: its page claimed the
                    // chapter's first position, in paged and in scroll mode alike.
                    sourceRange: frame.box.imageSourceRange,
                    // A block-level replaced element has no line run, so the
                    // attachment is the ONLY carrier of its DOM identity. These
                    // were hardcoded to `-1`/`nil`, which erased the ancestor
                    // anchor of every `<a href><img style="display:block"></a>`.
                    nodeID: attachment.nodeID,
                    linkTarget: attachment.linkTarget,
                    writingMode: writingMode,
                    rect: rect,
                    alt: nil,
                    lineSerial: serial,
                    rotation: frame.rotation,
                    objectFit: frame.box.styleObjectFit
                ))
            }
            if stack[index].lineIndex < stack[index].box.lines.count {
                let line = stack[index].box.lines[stack[index].lineIndex]
                if !stack[index].inlineDecorationsEmitted {
                    stack[index].inlineDecorationsEmitted = true
                    if let shared = stack[index].sharedLineSerial {
                        currentLineSerial = shared
                    } else {
                        lineSerialCounter += 1
                        currentLineSerial = lineSerialCounter
                    }
                    if !line.inlineDecorations.isEmpty {
                        let frame = stack[index]
                        return .inlineLineStart(StepInlineLineStart(
                            placementRect: DocumentRect(rawValue: CGRect(
                                x: frame.contentOrigin.x + line.contentX,
                                y: frame.contentOrigin.y + line.top,
                                width: frame.box.contentSize.width, height: line.height
                            )),
                            fills: line.inlineDecorations.map { decoration in
                                let style = decoration.owner.style
                                return StepFill(
                                    rect: DocumentRect(rawValue: decoration.rect.offsetBy(
                                        dx: frame.contentOrigin.x + line.contentX, dy: frame.contentOrigin.y)),
                                    color: style.backgroundColor ?? .clear,
                                    cornerRadius: style.borderRadius,
                                    borderTop: Self.edge(style.borderTopWidth, style.borderTopStyle, style.borderTopColor, currentColor: style.color),
                                    borderBottom: Self.edge(style.borderBottomWidth, style.borderBottomStyle, style.borderBottomColor, currentColor: style.color),
                                    borderLeft: decoration.paintsStartEdge ? Self.edge(style.borderLeftWidth, style.borderLeftStyle, style.borderLeftColor, currentColor: style.color) : .zero,
                                    borderRight: decoration.paintsEndEdge ? Self.edge(style.borderRightWidth, style.borderRightStyle, style.borderRightColor, currentColor: style.color) : .zero,
                                    nodeID: decoration.owner.nodeID, writingMode: writingMode,
                                    rotation: frame.rotation,
                                    followsTextColor: Self.bordersFollowTextColor(style, widths: EdgeSizes(
                                        top: style.borderTopWidth, right: decoration.paintsEndEdge ? style.borderRightWidth : 0,
                                        bottom: style.borderBottomWidth, left: decoration.paintsStartEdge ? style.borderLeftWidth : 0)),
                                    backgroundLayer: backgroundLayer(for: style)
                                )
                            },
                            lineSerial: currentLineSerial
                        ))
                    }
                }
                if stack[index].listMarkerIndex < line.listMarkers.count {
                    let placed = line.listMarkers[stack[index].listMarkerIndex]
                    stack[index].listMarkerIndex += 1
                    let frame = stack[index]
                    // The item is this box or one of its ancestors, so it is on
                    // the stack; its border box start is where the marker ends.
                    guard let item = stack.last(where: { $0.box === placed.marker.listItem }) else {
                        assertionFailure("a list marker's line is outside its list item")
                        continue
                    }
                    return listMarkerStep(
                        placed.marker, borderStart: Self.markerEdge(item, floatShift: placed.floatShift),
                        rightToLeft: item.box.styleIsRightToLeft,
                        lineBox: CGRect(x: frame.contentOrigin.x + line.contentX, y: frame.contentOrigin.y + line.top,
                                        width: frame.box.contentSize.width, height: line.height),
                        baseline: frame.contentOrigin.y + line.baseline + placed.blockShift,
                        sourceLocation: line.runs.first?.sourceRange.location ?? placed.marker.sourceLocation,
                        lineSerial: currentLineSerial, rotation: item.rotation)
                }
                if stack[index].runIndex < line.runs.count {
                    let run = line.runs[stack[index].runIndex]
                    stack[index].runIndex += 1
                    if run.isDecorationEdge { continue }
                    let frame = stack[index]
                    if let unit = run.inlineBlock {
                        // The box's margin box sits on the line's baseline at its
                        // own (§10.8.1); its content is walked like any box's,
                        // as part of this line.
                        let metrics = unit.atomicInlineMetrics(verticalAlignOffset: run.style.verticalAlignOffset)
                        let marginTop = frame.contentOrigin.y + line.baseline - metrics.ascent
                        var unitFrame = Self.makeFrame(unit, contentOrigin: CGPoint(
                            x: frame.contentOrigin.x + line.contentX + run.x
                                + unit.margins.left + unit.borders.left + unit.padding.left,
                            y: marginTop + unit.margins.top + unit.borders.top + unit.padding.top
                        ), parentRotation: frame.rotation)
                        unitFrame.sharedLineSerial = currentLineSerial
                        unitFrame.pendingLineBox = DocumentRect(rawValue: CGRect(
                            x: frame.contentOrigin.x + line.contentX,
                            y: frame.contentOrigin.y + line.top,
                            width: frame.box.contentSize.width, height: line.height
                        ))
                        stack.append(unitFrame)
                        continue
                    }
                    if let ruby = run.ruby {
                        return .ruby(StepRuby(
                            placementRect: DocumentRect(rawValue: CGRect(
                                x: frame.contentOrigin.x + line.contentX + run.x,
                                y: frame.contentOrigin.y + line.top,
                                width: run.width,
                                height: line.height
                            )),
                            baseBaselineY: frame.contentOrigin.y + line.baseline,
                            ruby: ruby,
                            originX: frame.contentOrigin.x + line.contentX + run.x,
                            writingMode: writingMode,
                            lineSerial: currentLineSerial,
                            rotation: frame.rotation,
                            textEmphasis: run.textEmphasis
                        ))
                    }
                    if let combined = run.combined {
                        // The line box, as for text; the cell's own place is the line's
                        // inline position and its centre line.
                        return .text(StepText(
                            sourceRange: run.sourceRange,
                            nodeID: run.nodeID,
                            linkTarget: run.linkTarget,
                            writingMode: writingMode,
                            rect: DocumentRect(rawValue: CGRect(
                                x: frame.contentOrigin.x + line.contentX + run.x,
                                y: frame.contentOrigin.y + line.top,
                                width: run.width,
                                height: line.height
                            )),
                            baselineY: frame.contentOrigin.y + line.baseline,
                            font: run.font,
                            color: run.style.color ?? .black,
                            ctLine: combined.line,
                            sourceMapping: .linear(shapedRange: NSRange(
                                location: 0, length: CTLineGetStringRange(combined.line).length)),
                            renderedTextOverride: nil,
                            isCombinedUpright: true,
                            lineSerial: currentLineSerial,
                            rotation: frame.rotation,
                            textEmphasis: run.textEmphasis
                        ))
                    }
                    if let atomic = run.atomic {
                        let rect = DocumentRect(rawValue: CGRect(
                            x: frame.contentOrigin.x + line.contentX + run.x,
                            y: frame.contentOrigin.y + line.baseline - (atomic.usedSize.height - atomic.descent),
                            width: atomic.usedSize.width,
                            height: atomic.usedSize.height
                        ))
                        #if DEBUG
                        // Gallery pagination diagnostics (画册 regression): the
                        // real DOM chain — documentY, line box, containing box
                        // frame, sibling offset, before pagination.
                        let cell = stack[index]
                        let walkLine = "\(BrowserLayoutDeviceDiagnostic.prefix) galleryImageWalk "
                            + "docY=\(String(format: "%.2f", rect.minY)) "
                            + "lineH=\(String(format: "%.2f", line.height)) "
                            + "lineTop=\(String(format: "%.2f", line.top)) "
                            + "contentX=\(String(format: "%.2f", line.contentX)) "
                            + "runX=\(String(format: "%.2f", run.x)) "
                            + "cellFrame=\(BrowserLayoutDeviceDiagnostic.rect(cell.box.frame.rawValue, space: "parentLocal")) "
                            + "cellContentOrigin=\(cell.contentOrigin.x), \(cell.contentOrigin.y) "
                            + "parentFrame=\(stack.count > 1 ? BrowserLayoutDeviceDiagnostic.rect(stack[stack.count-2].box.frame.rawValue, space: "parentLocal") : "none") "
                            + "atomicSize=\(atomic.usedSize.width)x\(atomic.usedSize.height)"
                        BrowserLayoutDeviceDiagnostic.summary(walkLine)
                        #endif
                        let endsLine = !line.runs[frame.runIndex...].contains {
                            !$0.isDecorationEdge && ($0.isAtomicUnit || $0.width > 0.001)
                        }
                        let lineBottom = frame.contentOrigin.y + line.top + line.height
                        return .image(StepImage(
                            source: atomic.source,
                            image: atomic.image,
                            sourceRange: run.sourceRange,
                            nodeID: run.nodeID,
                            linkTarget: run.linkTarget,
                            writingMode: writingMode,
                            rect: rect,
                            alt: nil,
                            trailingLineExtent: endsLine ? max(0, lineBottom - rect.maxY) : 0,
                            lineSerial: currentLineSerial,
                            rotation: frame.rotation,
                            objectFit: run.styleObjectFit
                        ))
                    }
                    let rect = DocumentRect(rawValue: CGRect(
                        x: frame.contentOrigin.x + line.contentX + run.x,
                        y: frame.contentOrigin.y + line.top,
                        width: run.width,
                        height: line.height
                    ))
                    return .text(StepText(
                        sourceRange: run.sourceRange,
                        nodeID: run.nodeID,
                        linkTarget: run.linkTarget,
                        writingMode: writingMode,
                        rect: rect,
                        baselineY: frame.contentOrigin.y + line.baseline,
                        font: run.font,
                        color: run.style.color ?? .black,
                        ctLine: line.ctLine,
                        // Generated text maps whole onto its empty source,
                        // as a ruby annotation does onto its base.
                        sourceMapping: run.generatedText == nil
                            ? .linear(shapedRange: run.shapedRange ?? run.sourceRange)
                            : .annotation(shapedRange: run.shapedRange ?? run.sourceRange),
                        renderedTextOverride: run.generatedText,
                        lineSerial: currentLineSerial,
                        rotation: frame.rotation,
                        textDecorations: run.textDecorations,
                        textEmphasis: run.textEmphasis,
                        isListCounter: Self.isInsideListCounter(run),
                        isAddedText: run.isAddedText
                    ))
                }
                stack[index].lineIndex += 1
                stack[index].runIndex = 0
                stack[index].listMarkerIndex = 0
                stack[index].inlineDecorationsEmitted = false
                continue
            }
            if stack[index].decorationStarted, !stack[index].decorationEndEmitted {
                stack[index].decorationEndEmitted = true
                let frame = stack[index]
                return .fillEnd(StepFillEnd(
                    nodeID: frame.box.debugNodeID,
                    originalEndY: frame.borderY + frame.box.frame.height,
                    isOutOfFlow: stack[...index].contains { $0.box.isAbsolutelyPositioned },
                    owner: ObjectIdentifier(frame.box),
                    trailingGap: discardableGap(at: index)
                ))
            }
            if let float = besideFloat?.inside, float == ObjectIdentifier(stack[index].box) {
                besideFloat?.inside = nil
            }
            let ended = stack[index].box
            if !ended.isAbsolutelyPositioned, !ended.isFloated {
                adjoiningMargin += max(0, LogicalGeometry.blockEnd(edge: ended.margins, mode: writingMode))
                if !isContinuous, ended.frame.height > 0.001 {
                    // Its own extent (content, border, padding, or a height it drew
                    // nothing in) lies between the margins before it and after it;
                    // the reader's paragraph spacing at its bottom (`trailingGap`) is
                    // a gap like the margin it joins, and is discarded at an unforced
                    // break with it (`discardableGap`). Counted once, by the paragraph
                    // it is under: a box that ends with that paragraph shares it.
                    let start = stack[index].borderY
                    let boxEnd = start + ended.frame.height
                    let gap = trailingGap(at: index)
                    let discardable = discardableGap(at: index)
                    if index > 0 { stack[index - 1].lastChildGap = (boxEnd, gap, discardable) }
                    adjoiningExtents.append((start, max(start, boxEnd - gap)))
                    if !ended.lines.isEmpty { adjoiningMargin += discardable }
                }
            }
            if ended.isAbsolutelyPositioned, let aside = marginsBesidePositioned.popLast() {
                adjoiningMargin = aside.margin
                adjoiningExtents = aside.extents
            }
            if stack[index].opensOverflow { overflowOpen -= 1 }
            stack.removeLast()
        }
        return nil
    }

    /// A list marker on the line box `lineBox` (document coordinates), paged
    /// with that line: a counter as zero-length text with no source of its own
    /// (`.wholeRange`, so selection, carets and links pass it by), a bullet as
    /// a fill placed like the line's inline decorations.
    /// Where a list item's marker sits against: its border box's left, moved past a float
    /// beside it, or its right when the item is right to left (no float shift there).
    @inline(never)
    private static func markerEdge(_ item: BoxFrame, floatShift: CGFloat) -> CGFloat {
        guard item.box.styleIsRightToLeft else { return item.borderX + floatShift }
        let box = item.box
        return item.borderX + box.borders.left + box.padding.left + box.contentSize.width
            + box.padding.right + box.borders.right
    }

    /// Whether a generated run is an inside list item's counter (`BoxTreeBuilder.appendInsideMarker`):
    /// of the generated text, only the marker takes its list item's own style; a `q`'s marks take
    /// the `q`'s and a reading the `rt`'s. A bullet says nothing (`DisplayTextItem.isListMarker`).
    @inline(never)
    private static func isInsideListCounter(_ run: LineRun) -> Bool {
        // Text the client added to the item is set in its style, and is not its counter.
        guard !run.isAddedText, let text = run.generatedText, !text.isEmpty else { return false }
        let style = run.style
        guard style.isListItem, style.listStylePosition == .inside,
              case .counter? = ListMarkerText(type: style.listStyleType, ordinal: 1) else { return false }
        return true
    }

    private func listMarkerStep(
        _ marker: ListMarker, borderStart: CGFloat, rightToLeft: Bool, lineBox: CGRect, baseline: CGFloat,
        sourceLocation: Int, lineSerial: Int, rotation: PaintTransform?
    ) -> Step {
        switch marker.paint(borderStart: borderStart, baseline: baseline, rightToLeft: rightToLeft) {
        case .text(let x, let width):
            guard case .text(let ctLine, let string, _) = marker.content else { preconditionFailure() }
            return .text(StepText(
                sourceRange: NSRange(location: sourceLocation, length: 0),
                nodeID: marker.nodeID,
                linkTarget: nil,
                writingMode: writingMode,
                rect: DocumentRect(rawValue: CGRect(x: x, y: lineBox.minY, width: width, height: lineBox.height)),
                baselineY: baseline,
                font: marker.font,
                color: marker.color,
                ctLine: ctLine,
                sourceMapping: .wholeRange,
                renderedTextOverride: string,
                lineSerial: lineSerial,
                rotation: rotation,
                isListCounter: true
            ))
        case .shape(let rect, let isFilled, let cornerRadius):
            let edge = isFilled ? BorderEdge.zero : BorderEdge(width: 1, color: marker.color, style: .solid)
            return .inlineLineStart(StepInlineLineStart(
                placementRect: DocumentRect(rawValue: lineBox),
                fills: [StepFill(
                    rect: DocumentRect(rawValue: rect),
                    color: isFilled ? marker.color : .clear,
                    cornerRadius: cornerRadius,
                    borderTop: edge, borderBottom: edge, borderLeft: edge, borderRight: edge,
                    nodeID: marker.nodeID,
                    writingMode: writingMode,
                    rotation: rotation,
                    followsTextColor: true
                )],
                lineSerial: lineSerial
            ))
        }
    }

    /// One side as painted: a nil colour is `currentColor`, the element's own
    /// text colour (measured: `border: 2px solid; color: blue` paints blue).
    private static func edge(_ width: CGFloat, _ style: BorderStyle, _ color: PlatformColor?,
                             currentColor: PlatformColor?) -> BorderEdge {
        BorderEdge(width: width, color: color ?? currentColor ?? .black, style: width > 0 ? style : .none)
    }

    /// True when a painted side takes `currentColor`: the fill then follows a
    /// theme change as the text does.
    private static func bordersFollowTextColor(_ style: ComputedStyle, widths: EdgeSizes) -> Bool {
        (widths.top > 0 && style.borderTopColor == nil) || (widths.right > 0 && style.borderRightColor == nil)
            || (widths.bottom > 0 && style.borderBottomColor == nil) || (widths.left > 0 && style.borderLeftColor == nil)
    }

    /// Feeds one step through the paging rules; returns a COMPLETED page when
    /// the step crosses a page boundary (or nil otherwise).
    mutating func place(_ step: Step) -> PageFragments? {
        // Fragment bytes are accounted by `BrowserChapterLayout`
        // (`refreshFragmentBytes`), which counts the finished pages and is the
        // only place that can release them again on eviction. Recording here as
        // well double-counted every fragment, and since eviction releases only
        // the layout's own figure, the second copy stayed on the tracker
        // forever — a chapter laid out and evicted leaked fragmentCount * 60
        // bytes of *accounting*, which is exactly the monotonic growth
        // MemoryTracker exists to disprove. One owner per artifact type.
        guard let top = pendingForcedBreak, step.takesForcedBreak else { return placeStep(step) }
        pendingForcedBreak = nil
        guard let ended = breakPage(before: top) else { return placeStep(step) }
        // The step lands on the page the break began; should it end that page too (a picture
        // taller than the page), its pages come after the one the break ended.
        if let placed = placeStep(step) { undeliveredPages.insert(placed, at: undeliveredHead) }
        return ended
    }

    private mutating func placeStep(_ step: Step) -> PageFragments? {
        switch step {
        case .inlineLineStart(let line):
            return placeInlineLineStart(line)
        case .monolith(let marker):
            return placeMonolith(marker)
        case .fill(let frag):
            return placeFill(frag)
        case .fillEnd(let end):
            return placeFillEnd(end)
        case .text(let frag):
            return placeText(frag)
        case .ruby(let ruby):
            return placeRuby(ruby)
        case .image(let frag):
            return placeImage(frag)
        }
    }

    /// Notes an author page break before `child`, about to be entered at `frame` as the next
    /// child of the box on top of the stack, for the next step placed: the box's own, or one
    /// after the box before it. Only in the flow of the page (`carriesForcedBreaks`): in a
    /// float, a flex container, a table or an inline-block, what sits beside the box stays on
    /// the page before. While the walk is gathered (`nextStep`), the steps placed next are not
    /// the box's, so the break waits for the gathering to end (`gatheredForcedBreak`); of the
    /// boxes one walk enters, the outermost's. A box that starts its parent, both breaking,
    /// breaks once, before the parent's margin box.
    @inline(never)
    private mutating func noteForcedBreak(before child: BlockBox, at frame: BoxFrame) {
        guard let parent = stack.last, parent.sharedLineSerial == nil, !child.isAbsolutelyPositioned else { return }
        let siblings = parent.box.children
        let index = parent.childIndex - 1
        // A break before the first box in its parent is the parent's, noted when that was
        // entered, or the chapter's start: a positioned box before it does not make a second.
        guard let previous = siblings[..<index].last(where: { !$0.isAbsolutelyPositioned }) else { return }
        // A float after the box that breaks goes to the next page too, with the box that
        // follows it: the break is before whichever of them starts higher.
        var last = index
        if Self.breaksPageAfter(previous) {
            last = siblings[index...].firstIndex { !$0.isOutOfFlow } ?? index
        } else {
            guard Self.canBreak(child), Self.breaksPageBefore(child) else { return }
            // Below such a float the box is past that break already, its own the same one.
            if previous.isFloated, let above = siblings[..<index].last(where: { !$0.isOutOfFlow }),
               Self.breaksPageAfter(above) { return }
        }
        guard stack.allSatisfy({ Self.carriesForcedBreaks($0.box) }) else { return }
        let contentStart = frame.borderY - child.frame.minY
        var top = CGFloat.infinity
        for box in siblings[index...last] where !box.isAbsolutelyPositioned {
            // A negative margin would leave the box's top above the page it starts.
            let margin = max(0, LogicalGeometry.blockStart(edge: box.margins, mode: writingMode))
            top = min(top, contentStart + box.frame.minY - margin)
        }
        // The margin after the break is kept while the content it goes before still starts on
        // the page. Kept over content it left no room for, it carried that content on to the
        // page after, and the page the break began was left with nothing on it.
        if let first = Self.firstPiece(in: siblings[index...], contentStart: contentStart) {
            let end = first.end - first.edge <= pageHeight ? first.end : first.edge + 1
            if end - top > pageHeight + 0.001 {
                top = last == index ? first.edge : min(first.edge, contentStart + siblings[last].frame.minY)
            }
        }
        if sideBySide == nil, besideFloat == nil, overflowEnd == nil {
            if pendingForcedBreak == nil { pendingForcedBreak = top }
        } else if gatheredForcedBreak?.walk != stepBudget {
            gatheredForcedBreak = (top, stepBudget)
        }
    }

    /// Whether a page break goes before `box`: its own, or its first child's, which is the box's
    /// too (CSS Fragmentation §3.1): the box's background, borders and list marker go to the new
    /// page with the child, not left at the foot of the page before.
    private static func breaksPageBefore(_ box: BlockBox) -> Bool {
        var box = box
        while !box.styleBreaksPageBefore {
            guard carriesForcedBreaks(box), let first = box.children.first(where: { !$0.isAbsolutelyPositioned }),
                  canBreak(first) else { return false }
            box = first
        }
        return true
    }

    /// Whether a page break goes after `box`: its own, or its last child's, which is the box's
    /// too (CSS Fragmentation §3.1), so it ends the page after the box's padding and border.
    private static func breaksPageAfter(_ box: BlockBox) -> Bool {
        var box = box
        while canBreak(box) {
            if box.styleBreaksPageAfter { return true }
            guard carriesForcedBreaks(box),
                  let last = box.children.last(where: { !$0.isAbsolutelyPositioned }) else { return false }
            box = last
        }
        return false
    }

    /// The first of `boxes` with anything in it, in a content box starting at `contentStart`:
    /// where its border box starts, and where the first piece of it pages cannot divide ends
    /// (its first line, or a float, a flex line or a band of table rows whole, as the walk
    /// places them).
    private static func firstPiece(
        in boxes: ArraySlice<BlockBox>, contentStart: CGFloat
    ) -> (edge: CGFloat, end: CGFloat)? {
        for box in boxes where !box.isAbsolutelyPositioned {
            let edge = contentStart + box.frame.minY
            if let line = box.flexItem?.lineRect { return (edge, contentStart + line.maxY) }
            if box.isFloated { return (edge, edge + box.frame.height + box.margins.bottom) }
            if box.tableBandRows > 1 { return (edge, edge + box.tableBandHeight) }
            if box.isRowOfSeveralCells { return (edge, edge + box.frame.height) }
            let inside = edge + box.borders.top + box.padding.top
            if let line = box.lines.first { return (edge, inside + line.top + line.height) }
            if let piece = firstPiece(in: box.children[...], contentStart: inside) { return (edge, piece.end) }
            if box.frame.height > 0 { return (edge, edge + box.frame.height) }
        }
        return nil
    }

    /// Whether a box can take a page break before or after it: in the flow, and not laid beside
    /// others.
    private static func canBreak(_ box: BlockBox) -> Bool {
        !box.isOutOfFlow && box.flexItem == nil && !box.style.display.isTableInternal
            && box.style.display != .tableCaption
    }

    /// Whether an author page break between the boxes inside `box` is honoured: `box` is in the
    /// flow, and neither lays its children side by side nor is laid beside others.
    private static func carriesForcedBreaks(_ box: BlockBox) -> Bool {
        canBreak(box) && !box.style.isFlexContainer && box.style.display != .table
    }

    /// Ends the page in progress for an author break before content whose margin box starts
    /// at `top` (walker document coordinates, before `flowShift`): that content starts the next
    /// page with its own block-start margin above it, and what lay between it and the content
    /// before goes with the page left (CSS Fragmentation §5.2). The page left is not stretched
    /// by 底部對齊: no line ran out of room on it. A page with nothing on it yet is not ended,
    /// so a break never leaves a page without a position to turn to.
    @inline(never)
    private mutating func breakPage(before top: CGFloat) -> PageFragments? {
        guard currentPageHasInk else { return nil }
        let target = currentIndex + 1
        flowShift += CGFloat(target) * pageHeight - (top + flowShift)
        let ended = advanceToPage(target)
        pageEntry = .forcedBreak
        forgetAdjoiningMargin()
        return ended
    }

    /// A float that fits a full fragmentainer is atomic. The structural marker
    /// is emitted before any of the float's paint/content, so one flowShift
    /// relocates the complete float and every following sibling together.
    /// A float taller than a page cannot move whole. Its lines and pictures
    /// break across pages like any block's, beside the text that flows around
    /// it (`nextStep`); only its first piece decides where it starts: when the
    /// picture of a figure does not fit under the text above it, the figure
    /// starts the next page, as a browser pushes a float whose first line does
    /// not fit, and the text beside it moves with it. A first piece taller than
    /// a page — a picture fitted to the page, with the rest of its line under
    /// it — fits no page whole and does not move the float: the picture moves
    /// itself (`placeImage`), and the text beside it, placed after it, follows.
    ///
    /// The line box of an inline-block is placed the same way, so a box that
    /// fits a page is never cut in two. One taller than a page cannot move
    /// whole; its lines then break across pages like any block's (a poem set
    /// in an inline-block to centre it can run for pages).
    private mutating func placeMonolith(_ step: StepMonolith) -> PageFragments? {
        guard !isContinuous else { return nil }

        let shiftedY = step.marginRect.minY + flowShift
        var target = landingPage(at: shiftedY)
        let pageLocalY = shiftedY - CGFloat(target) * pageHeight
        let mustFit = step.marginRect.height <= pageHeight
            ? step.marginRect.height
            : step.leadingPieceEnd.map { $0 - step.marginRect.minY }
        if let mustFit, mustFit <= pageHeight,
           pageLocalY + mustFit > pageHeight + 0.001 {
            target += 1
            let movedY = CGFloat(target) * pageHeight
            flowShift += movedY - shiftedY
        }
        let flushed = advanceToPage(target, overflowLineHeight: step.overflowLineHeight)
        // The margin walked before a box in the flow ends at its top. Settled only at the box's
        // first line, it was taken again from a line its row sets lower than its top (a flex
        // line aligned to its end), after the move had already left it on the page before, and
        // lifted the row's taller items above the page top. A float's margin box is no end of
        // it: the margin goes on to the flow's next content, which settles it, and a float that
        // starts a page sits at its top with the text beside it, as WebKit sets it.
        if !step.isOutOfFlow {
            _ = discardMarginAdjoiningBreak(step.marginRect.minY + flowShift, target: target)
        }
        return flushed
    }

    /// Walks until the next page completes. Returns the page, or nil when the
    /// walk is exhausted (flushing the final partial page).
    ///
    /// The first page keeps the margins before its first content only while that content
    /// still starts on it. A title page lowers its title with a percentage margin,
    /// `margin-top: 40%`, which resolves against the page's width: on an iPhone held
    /// sideways that is more than a page, and the first page held nothing but the
    /// background — 157 chapters of six books in the 2026-11-23 census, the page before
    /// every 卷 or 章 title. A first page that ends with nothing on it is walked again
    /// without those margins, as a page after a break is, and the walk goes on from there
    /// when content then starts on it; the rest of the chapter moves up a page with it.
    /// Where the margins were not what left the page empty — a box of fixed height painted
    /// with a background — the page stays as it was.
    mutating func layoutNextPage() -> PageFragments? {
        if undeliveredHead < undeliveredPages.count {
            defer {
                undeliveredHead += 1
                if undeliveredHead == undeliveredPages.count {
                    undeliveredPages.removeAll(keepingCapacity: true)
                    undeliveredHead = 0
                }
            }
            return undeliveredPages[undeliveredHead]
        }
        while let step = nextStep() {
            guard let page = place(step) else { continue }
            if page.index == 0, keepsLeadingMargin, !Self.hasInk(page.fragments) {
                var withoutMargin = PageWalker(
                    box: rootBox, pageSize: pageRect.rawValue.size, writingMode: writingMode,
                    contentInsets: contentInsets, isContinuous: isContinuous,
                    bottomJustify: bottomJustify, honorsPageBreaks: honorsPageBreaks,
                    keepsLeadingMargin: false
                )
                if let first = withoutMargin.layoutNextPage(), Self.hasInk(first.fragments) {
                    self = withoutMargin
                    return first
                }
            }
            return page
        }
        if !currentPage.isEmpty {
            // The end of the flow, not a full column: the last page keeps its lines where they are.
            finalizeActiveDecorationsForCurrentPage()
            let page = PageFragments(index: currentIndex, pageRect: pageRect, fragments: currentPage)
            completedPages.append(page)
            currentPage = []
            currentPageLineSerials = []
            currentIndex += 1
            return page
        }
        return nil
    }

    // MARK: - Paging rules (single source of truth with the batch path)

    /// True when the in-progress page already carries visible content (text or
    /// an image). Box backgrounds/borders alone do not count: a body-background
    /// fill spans the whole page and would otherwise make every page look
    /// occupied.
    private var currentPageHasInk: Bool { Self.hasInk(currentPage) }

    private static func hasInk(_ fragments: [Fragment]) -> Bool {
        for fragment in fragments {
            switch fragment {
            case .text, .image: return true
            case .fill: continue
            case .group(let children): if hasInk(children) { return true }
            }
        }
        return false
    }

    /// - Parameter overflowLineHeight: the line box height of the text line (or ruby,
    ///   a line's inline decorations, or the line an inline-block sits on) moving to
    ///   `target` because it no longer fits —
    ///   the page ends because its column is full of text, the one case 底部對齊
    ///   stretches. nil when an image, a float or a box start leaves the page.
    /// The page a step at `shiftedY` (walker document coordinates, after `flowShift`)
    /// starts on, a step a rounding error above a page's top counting as on that page.
    /// A float moved to the next page puts its picture at that page's top less such an
    /// error (2099.99999 on 700pt pages); counted on the page before, the picture had no
    /// room left there, shrank to a point, and the text beside it rose above the page by
    /// the picture's height.
    private func landingPage(at shiftedY: CGFloat) -> Int {
        max(0, Int(floor((shiftedY + 0.001) / pageHeight)))
    }

    private mutating func advanceToPage(_ target: Int, overflowLineHeight: CGFloat? = nil) -> PageFragments? {
        var flushed: PageFragments? = nil
        while target > currentIndex {
            finalizeActiveDecorationsForCurrentPage()
            if let overflowLineHeight, flushed == nil, bottomJustify {
                currentPage = bottomJustifiedCurrentPage(overflowLineHeight: overflowLineHeight)
            }
            let page = PageFragments(index: currentIndex, pageRect: pageRect, fragments: currentPage)
            completedPages.append(page)
            if flushed == nil { flushed = page } else { undeliveredPages.append(page) }
            currentIndex += 1
            currentPage = []
            currentPageLineSerials = []
            appendActiveDecorationFragmentsForCurrentPage()
            // Pagination itself ran out of room: an UNFORCED break. An author
            // break sets `.forcedBreak` after this (`breakPage(before:)`).
            pageEntry = .unforcedBreak
        }
        return flushed
    }

    /// CSS Fragmentation §4.2 — discards the margin adjoining an UNFORCED
    /// fragmentainer break (the next box's block-start margin collapsed with the
    /// previous box's block-end margin), returning the possibly-raised block
    /// position. Applies to every step kind; call once per placed step, after
    /// `advanceToPage`, so the entry kind and ink state describe the page the
    /// content actually lands on.
    ///
    /// Deliberately narrow, per the three conditions the rule depends on:
    /// - only `unforcedBreak` — `flowStart` keeps the document's leading margin
    ///   and `forcedBreak` keeps the margin the author put after the break;
    /// - only while the page carries no ink, so a page with content on it can
    ///   never have a later margin swallowed;
    /// - bounded by the margin itself AND by the distance from the fragmentainer
    ///   top to the first border, padding, box or content on the page
    ///   (`adjoiningExtents`), so border/padding are never eaten and content
    ///   never rises above the page top.
    private mutating func discardMarginAdjoiningBreak(_ blockStart: CGFloat, target: Int) -> CGFloat {
        guard target == currentIndex, discardsAdjoiningMargin else {
            forgetAdjoiningMargin()
            return blockStart
        }
        return discardAdjoiningMargin(blockStart, pageTop: CGFloat(target) * pageHeight)
    }

    /// Discards the margins walked since the last placed step that lie between
    /// `pageTop` and `blockStart`, and starts counting again.
    private mutating func discardAdjoiningMargin(_ blockStart: CGFloat, pageTop: CGFloat) -> CGFloat {
        let margin = adjoiningMargin
        let extents = adjoiningExtents
        forgetAdjoiningMargin()
        // The margin adjoining the break ends where the first border, padding or
        // box reaching onto this page begins (the page top, for one cut by the
        // break).
        var limit = blockStart
        if let first = extents.first(where: { $0.end + flowShift > pageTop + 0.001 }) {
            limit = min(limit, max(pageTop, first.start + flowShift))
        }
        let discard = min(margin, limit - pageTop)
        guard discard > 0 else { return blockStart }
        // The discarded margin is removed from the flow, so later content moves
        // up with it — same mechanism as any other displacement.
        flowShift -= discard
        return blockStart - discard
    }

    private mutating func forgetAdjoiningMargin() {
        adjoiningMargin = 0
        adjoiningExtents.removeAll(keepingCapacity: true)
    }

    /// Whether the page in progress discards the margin adjoining its next content: it was
    /// entered by an unforced break, or it is the first page walked without its leading
    /// margin, and nothing is on it yet.
    private var discardsAdjoiningMargin: Bool {
        guard !currentPageHasInk else { return false }
        switch pageEntry {
        case .unforcedBreak, .flowStartWithoutLeadingMargin: return true
        case .flowStart, .forcedBreak: return false
        }
    }

    /// On a page that discards the margin adjoining its next content, the margin goes
    /// before the content picks its page. Discarded only once the page was picked, a margin
    /// taller than the room left carried the content onto the next page first, and this
    /// one was emitted with nothing on it.
    ///
    /// Content that margins carry past the page in progress starts after a break at that
    /// page's end, and the margins on the far side of it are discarded from the next page's
    /// top. Discarded only once the page was picked, a margin taller than a page carried the
    /// content over whole pages that held nothing.
    private mutating func discardMarginBeforeChoosingPage(_ blockStart: CGFloat) {
        if discardsAdjoiningMargin {
            _ = discardMarginAdjoiningBreak(blockStart, target: currentIndex)
            return
        }
        let nextPageTop = CGFloat(currentIndex + 1) * pageHeight
        guard !isContinuous, blockStart > nextPageTop + 0.001 else { return }
        _ = discardAdjoiningMargin(blockStart, pageTop: nextPageTop)
    }

    private mutating func placeInlineLineStart(_ step: StepInlineLineStart) -> PageFragments? {
        var flushed: PageFragments?
        if !isContinuous {
            discardMarginBeforeChoosingPage(step.placementRect.minY + flowShift)
            let shiftedY = step.placementRect.minY + flowShift
            var target = landingPage(at: shiftedY)
            if step.placementRect.height <= pageHeight,
               shiftedY - CGFloat(target) * pageHeight + step.placementRect.height > pageHeight + 0.001 {
                target += 1
                flowShift += CGFloat(target) * pageHeight - shiftedY
            }
            flushed = advanceToPage(target, overflowLineHeight: step.placementRect.height)
            _ = discardMarginAdjoiningBreak(step.placementRect.minY + flowShift, target: target)
        }
        for fill in step.fills {
            let document = DocumentRect(rawValue: fill.rect.rawValue.offsetBy(dx: 0, dy: flowShift))
            var fragment = FillFragment(
                rect: canvasRect(forDocument: document, pageIndex: currentIndex),
                documentRect: fill.rect, color: fill.color, cornerRadius: fill.cornerRadius,
                borderTop: fill.borderTop, borderBottom: fill.borderBottom,
                borderLeft: fill.borderLeft, borderRight: fill.borderRight,
                nodeID: fill.nodeID, writingMode: fill.writingMode,
                followsTextColor: fill.followsTextColor
            )
            fragment.paintTransform = pageTransform(fill.rotation, displacementY: flowShift, pageIndex: currentIndex)
            fragment.backgroundLayer = fill.backgroundLayer
            fragment.hostDecoration = fill.hostDecoration
            appendToCurrentPage(.fill(fragment), lineSerial: step.lineSerial)
        }
        return flushed
    }

    /// Re-expresses a step's document-space transform for the page canvas,
    /// applying the same document-space displacement the fragment's rect
    /// received, then the document → page translation.
    private func pageTransform(
        _ rotation: PaintTransform?,
        displacementY: CGFloat,
        pageIndex: Int
    ) -> PaintTransform? {
        guard let rotation else { return nil }
        return rotation
            .rebased(by: CGPoint(
                x: contentInsets.left,
                y: displacementY - CGFloat(pageIndex) * pageHeight + contentInsets.top
            ))
    }

    private mutating func placeText(_ step: StepText) -> PageFragments? {
        if isContinuous {
            // No break can occur, so nothing is ever relocated and `flowShift`
            // stays zero: the document position IS the final position.
            let canvas = canvasRect(forDocument: step.rect, pageIndex: 0)
            var fragment = TextFragment(
                sourceRange: step.sourceRange,
                nodeID: step.nodeID,
                linkTarget: step.linkTarget,
                writingMode: step.writingMode,
                rect: canvas,
                documentRect: step.rect,
                baselineY: canvas.minY + (step.baselineY - step.rect.minY),
                font: step.font,
                color: step.color,
                ctLine: step.ctLine,
                sourceMapping: step.sourceMapping,
                renderedTextOverride: step.renderedTextOverride
            )
            fragment.isCombinedUpright = step.isCombinedUpright
            fragment.isListCounter = step.isListCounter
            fragment.isAddedContent = step.isAddedText
            fragment.textDecorations = step.textDecorations
            fragment.textEmphasis = step.textEmphasis
            fragment.paintTransform = pageTransform(step.rotation, displacementY: 0, pageIndex: 0)
            appendToCurrentPage(.text(fragment), lineSerial: step.lineSerial)
            return nil
        }
        discardMarginBeforeChoosingPage(step.rect.minY + flowShift)
        let shiftedY = step.rect.minY + flowShift
        var target = landingPage(at: shiftedY)
        let pageLocalY = shiftedY - CGFloat(target) * pageHeight
        var adjustedDocY = shiftedY
        // Line boxes never split: a line that fits a page but not the
        // remaining space moves wholesale to the next page, carrying every
        // later line with it (flowShift) so the pushed line cannot overlap the
        // line that used to follow it.
        if step.rect.height <= pageHeight, pageLocalY + step.rect.height > pageHeight + 0.001 {
            target += 1
            adjustedDocY = CGFloat(target) * pageHeight
            flowShift += adjustedDocY - shiftedY
        }
        let flushed = advanceToPage(target, overflowLineHeight: step.rect.height)
        adjustedDocY = discardMarginAdjoiningBreak(adjustedDocY, target: target)
        let adjustedDoc = DocumentRect(rawValue: CGRect(
            x: step.rect.minX, y: adjustedDocY,
            width: step.rect.width, height: step.rect.height
        ))
        let canvas = canvasRect(forDocument: adjustedDoc, pageIndex: currentIndex)
        var fragment = TextFragment(
            sourceRange: step.sourceRange,
            nodeID: step.nodeID,
            linkTarget: step.linkTarget,
            writingMode: step.writingMode,
            rect: canvas,
            documentRect: step.rect,
            baselineY: canvas.minY + (step.baselineY - step.rect.minY),
            font: step.font,
            color: step.color,
            ctLine: step.ctLine,
            sourceMapping: step.sourceMapping,
            renderedTextOverride: step.renderedTextOverride
        )
        fragment.isCombinedUpright = step.isCombinedUpright
        fragment.isListCounter = step.isListCounter
        fragment.isAddedContent = step.isAddedText
        fragment.textDecorations = step.textDecorations
        fragment.textEmphasis = step.textEmphasis
        fragment.paintTransform = pageTransform(
            step.rotation,
            displacementY: adjustedDocY - step.rect.minY,
            pageIndex: currentIndex
        )
        appendToCurrentPage(.text(fragment), lineSerial: step.lineSerial)
        return flushed
    }

    private mutating func placeRuby(_ step: StepRuby) -> PageFragments? {
        if isContinuous {
            appendToCurrentPage(makeRubyGroup(step, displacementY: 0, pageIndex: 0), lineSerial: step.lineSerial)
            return nil
        }

        discardMarginBeforeChoosingPage(step.placementRect.minY + flowShift)
        let shiftedY = step.placementRect.minY + flowShift
        var target = landingPage(at: shiftedY)
        let pageLocalY = shiftedY - CGFloat(target) * pageHeight
        var adjustedDocY = shiftedY
        if step.placementRect.height <= pageHeight,
           pageLocalY + step.placementRect.height > pageHeight + 0.001 {
            target += 1
            adjustedDocY = CGFloat(target) * pageHeight
            flowShift += adjustedDocY - shiftedY
        }
        let flushed = advanceToPage(target, overflowLineHeight: step.placementRect.height)
        adjustedDocY = discardMarginAdjoiningBreak(adjustedDocY, target: target)
        appendToCurrentPage(makeRubyGroup(
            step,
            displacementY: adjustedDocY - step.placementRect.minY,
            pageIndex: currentIndex
        ), lineSerial: step.lineSerial)
        return flushed
    }

    private func makeRubyGroup(
        _ step: StepRuby,
        displacementY: CGFloat,
        pageIndex: Int
    ) -> Fragment {
        let ruby = step.ruby
        let baseBaseline = step.baseBaselineY + displacementY
        /// A gaiji or a 縦中横 cell of a line of the ruby, starting `x` along the line whose
        /// baseline is `baseline`; nil for a piece of text. Emphasis marks go on the base only.
        func cell(_ piece: RubyLinePiece, of line: RubyLine, x: CGFloat, baseline: CGFloat,
                  sourceRange: NSRange, linkTarget: String?, isBase: Bool) -> Fragment? {
            if let atomic = piece.atomic {
                // Drawn where its character stands on the line, as an inline picture is
                // (`StepImage`), its bottom on the baseline or centred across it.
                let document = DocumentRect(rawValue: CGRect(
                    x: x,
                    y: baseline - (atomic.usedSize.height - atomic.descent),
                    width: atomic.usedSize.width,
                    height: atomic.usedSize.height
                ))
                let canvas = canvasRect(forDocument: document, pageIndex: pageIndex)
                var fragment = ImageFragment(
                    source: atomic.source,
                    image: atomic.image,
                    sourceRange: sourceRange,
                    nodeID: piece.nodeID,
                    linkTarget: linkTarget,
                    writingMode: step.writingMode,
                    rect: canvas,
                    documentRect: document,
                    alt: nil
                )
                fragment.tiling = ObjectFit.tiling(piece.style.objectFit, natural: atomic.image.size,
                                                   box: canvas.rawValue, writingMode: step.writingMode)
                fragment.paintTransform = pageTransform(step.rotation, displacementY: displacementY, pageIndex: pageIndex)
                return .image(fragment)
            }
            guard let combined = piece.combined else { return nil }
            // Its place along the line and the line's centre line, which turning to the page
            // makes one upright em square (`LogicalFlow`).
            let document = DocumentRect(rawValue: CGRect(
                x: x,
                y: baseline - line.ascent,
                width: combined.em,
                height: line.ascent + line.descent
            ))
            let canvas = canvasRect(forDocument: document, pageIndex: pageIndex)
            var fragment = TextFragment(
                sourceRange: sourceRange,
                nodeID: piece.nodeID,
                linkTarget: linkTarget,
                writingMode: step.writingMode,
                rect: canvas,
                documentRect: document,
                baselineY: canvas.minY + line.ascent,
                font: piece.font,
                color: piece.style.color ?? .black,
                ctLine: combined.line,
                // A reading's cell has no characters of the source: it maps to the whole base,
                // as the reading's text does, and says its own.
                sourceMapping: isBase
                    ? .linear(shapedRange: NSRange(location: 0, length: CTLineGetStringRange(combined.line).length))
                    : .wholeRange,
                renderedTextOverride: isBase ? nil : combined.unit.text
            )
            fragment.isCombinedUpright = true
            if isBase {
                // One mark for the cell, as for a 縦中横 cell outside a ruby (`TextEmphasisLayout`).
                fragment.textEmphasis = step.textEmphasis
                fragment.textEmphasis?.cell = true
            }
            fragment.paintTransform = pageTransform(step.rotation, displacementY: displacementY, pageIndex: pageIndex)
            return .text(fragment)
        }
        var children: [Fragment] = zip(ruby.base.pieces, ruby.basePieceShifts).map { piece, shift in
            if let cell = cell(piece, of: ruby.base, x: step.originX + ruby.baseOffsetX + shift + piece.x,
                               baseline: baseBaseline, sourceRange: piece.sourceRange, linkTarget: piece.linkTarget,
                               isBase: true) {
                return cell
            }
            let document = DocumentRect(rawValue: CGRect(
                x: step.originX + ruby.baseOffsetX + shift + piece.x,
                y: baseBaseline - ruby.base.ascent,
                width: piece.width,
                height: ruby.base.ascent + ruby.base.descent
            ))
            let canvas = canvasRect(forDocument: document, pageIndex: pageIndex)
            var fragment = TextFragment(
                sourceRange: piece.sourceRange,
                nodeID: piece.nodeID,
                linkTarget: piece.linkTarget,
                writingMode: step.writingMode,
                rect: canvas,
                documentRect: document,
                baselineY: canvas.minY + ruby.base.ascent,
                font: piece.font,
                color: piece.style.color ?? .black,
                ctLine: ruby.base.line,
                sourceMapping: .linear(shapedRange: piece.shapedRange),
                renderedTextOverride: nil
            )
            fragment.textEmphasis = step.textEmphasis
            fragment.paintTransform = pageTransform(step.rotation, displacementY: displacementY, pageIndex: pageIndex)
            return .text(fragment)
        }

        let annotations = ruby.inner.map { ($0.line, $0.offsetX, $0.baselineOffset) }
            + [(ruby.annotation, ruby.annotationOffsetX, ruby.annotationBaselineOffset)]
        for (annotation, offsetX, baselineOffset) in annotations {
            let annotationBaseline = baseBaseline + baselineOffset
            children.append(contentsOf: annotation.pieces.map { piece in
                if let cell = cell(piece, of: annotation, x: step.originX + offsetX + piece.x,
                                   baseline: annotationBaseline, sourceRange: ruby.unit.sourceRange,
                                   linkTarget: piece.linkTarget ?? ruby.unit.linkTarget, isBase: false) {
                    return cell
                }
                let document = DocumentRect(rawValue: CGRect(
                    x: step.originX + offsetX + piece.x,
                    y: annotationBaseline - annotation.ascent,
                    width: piece.width,
                    height: annotation.ascent + annotation.descent
                ))
                let canvas = canvasRect(forDocument: document, pageIndex: pageIndex)
                var fragment = TextFragment(
                    sourceRange: ruby.unit.sourceRange,
                    nodeID: piece.nodeID,
                    linkTarget: piece.linkTarget ?? ruby.unit.linkTarget,
                    writingMode: step.writingMode,
                    rect: canvas,
                    documentRect: document,
                    baselineY: canvas.minY + annotation.ascent,
                    font: piece.font,
                    color: piece.style.color ?? .black,
                    ctLine: annotation.line,
                    sourceMapping: annotation.pieces.count == 1 ? .wholeRange : .annotation(shapedRange: piece.shapedRange),
                    renderedTextOverride: piece.text
                )
                fragment.paintTransform = pageTransform(step.rotation, displacementY: displacementY, pageIndex: pageIndex)
                return .text(fragment)
            })
        }
        return .group(children)
    }

    private mutating func placeFill(_ step: StepFill) -> PageFragments? {
        if isContinuous {
            var fragment = FillFragment(
                rect: canvasRect(forDocument: step.rect, pageIndex: 0),
                documentRect: step.rect,
                color: step.color,
                cornerRadius: step.cornerRadius,
                borderTop: step.borderTop, borderBottom: step.borderBottom,
                borderLeft: step.borderLeft, borderRight: step.borderRight,
                nodeID: step.nodeID,
                writingMode: step.writingMode,
                followsTextColor: step.followsTextColor
            )
            fragment.paintTransform = pageTransform(step.rotation, displacementY: 0, pageIndex: 0)
            fragment.backgroundLayer = step.backgroundLayer
            fragment.hostDecoration = step.hostDecoration
            appendToCurrentPage(.fill(fragment), lineSerial: step.lineSerial)
            return nil
        }
        discardMarginBeforeChoosingPage(step.rect.minY + flowShift)
        var shiftedStartY = step.rect.minY + flowShift
        var target = landingPage(at: shiftedStartY)
        // A box whose first line fits a page under its top, but not this one, goes to the
        // next page with that line (`firstLineKeep`). Only from a page that already shows
        // something: moved off a page holding nothing, the box would leave that page blank,
        // where its line is laid out on it as before (an inline picture shrinks to the room
        // left). The page it leaves ends at a box start, which 底部對齊 does not stretch:
        // the room left there is the box's own top, not a line gap.
        if let end = step.firstLineEnd, end - step.rect.minY <= pageHeight,
           target == currentIndex, currentPageHasInk,
           shiftedStartY - CGFloat(target) * pageHeight + (end - step.rect.minY) > pageHeight + 0.001 {
            target += 1
            flowShift += CGFloat(target) * pageHeight - shiftedStartY
            shiftedStartY = step.rect.minY + flowShift
        }
        let flushed = advanceToPage(target)
        let adjustedStartY = discardMarginAdjoiningBreak(shiftedStartY, target: target)
        let decoration = ActiveDecoration(
            id: nextDecorationID,
            step: step,
            startY: adjustedStartY
        )
        nextDecorationID += 1
        activeDecorations.append(decoration)
        upsertDecorationFragment(
            decoration,
            endY: step.rect.maxY + flowShift,
            isFinal: false,
            pageIndex: currentIndex
        )
        return flushed
    }

    private mutating func placeFillEnd(_ step: StepFillEnd) -> PageFragments? {
        guard !isContinuous else { return nil }
        let ends = { (decoration: ActiveDecoration) in
            step.owner.map { decoration.step.owner == $0 } ?? (decoration.step.nodeID == step.nodeID)
        }
        let decorations = activeDecorations.filter(ends)
        guard !decorations.isEmpty else {
            return nil
        }
        let latestStart = decorations.map(\.startY).max() ?? 0
        var finalEndY = max(latestStart, step.originalEndY + flowShift)
        // A break in the reader's paragraph spacing at the box's bottom discards the rest of
        // it, as it does a margin (`discardAdjoiningMargin`): the box ends with the page its
        // content ends on. Reaching onto the next page with nothing but that spacing, it took
        // the top of that page, and the next box, whose first line no longer fitted under
        // its own top there, left the page holding only those two backgrounds.
        if step.trailingGap > 0, !step.isOutOfFlow {
            let contentEnd = finalEndY - step.trailingGap
            let pageEnd = (floor((contentEnd - 0.001) / pageHeight) + 1) * pageHeight
            if finalEndY > pageEnd + 0.001 { finalEndY = max(latestStart, pageEnd) }
        }
        // An absolutely positioned box ends where the flow has not reached: its
        // slice ends with the page in progress, or the cursor would carry the
        // content after it onto a later page above its own position.
        let finalPage = step.isOutOfFlow ? currentIndex : max(0, Int(floor((finalEndY - 0.001) / pageHeight)))
        let flushed = advanceToPage(finalPage)
        for decoration in decorations {
            upsertDecorationFragment(
                decoration,
                endY: max(decoration.startY, finalEndY),
                isFinal: true,
                pageIndex: currentIndex
            )
        }
        activeDecorations.removeAll(where: ends)
        return flushed
    }

    /// Finalizes the open slices on a page that is about to be emitted. Their
    /// owning boxes have not ended, therefore each slice reaches the page's
    /// block-end and cannot carry a block-end border or lower corner radius.
    private mutating func finalizeActiveDecorationsForCurrentPage() {
        let pageEnd = CGFloat(currentIndex + 1) * pageHeight
        for decoration in activeDecorations {
            upsertDecorationFragment(
                decoration,
                endY: pageEnd,
                isFinal: false,
                pageIndex: currentIndex
            )
        }
    }

    /// A continuation decoration paints before the continued descendants on a
    /// new fragmentainer. Active decorations are kept in ancestor/start order,
    /// preserving the same background stacking as the document walk.
    private mutating func appendActiveDecorationFragmentsForCurrentPage() {
        let provisionalEnd = CGFloat(currentIndex + 1) * pageHeight
        for decoration in activeDecorations {
            upsertDecorationFragment(
                decoration,
                endY: provisionalEnd,
                isFinal: false,
                pageIndex: currentIndex
            )
        }
    }

    private mutating func upsertDecorationFragment(
        _ decoration: ActiveDecoration,
        endY: CGFloat,
        isFinal: Bool,
        pageIndex: Int
    ) {
        guard pageIndex == currentIndex,
              let fragment = makeDecorationFragment(
                decoration,
                endY: endY,
                isFinal: isFinal,
                pageIndex: pageIndex
              ) else { return }

        if let existing = currentPage.lastIndex(where: { item in
            guard case .fill(let fill) = item else { return false }
            return fill.decorationID == decoration.id
        }) {
            currentPage[existing] = .fill(fragment)
        } else {
            appendToCurrentPage(.fill(fragment), lineSerial: decoration.step.lineSerial)
        }
    }

    private func makeDecorationFragment(
        _ decoration: ActiveDecoration,
        endY: CGFloat,
        isFinal: Bool,
        pageIndex: Int
    ) -> FillFragment? {
        let pageStart = CGFloat(pageIndex) * pageHeight
        let pageEnd = pageStart + pageHeight
        let fragmentStart = max(decoration.startY, pageStart)
        let fragmentEnd = min(max(endY, fragmentStart), pageEnd)
        guard fragmentEnd - fragmentStart > 0.0001 else { return nil }

        // The page its fill landed on (`placeFill`), by the same rule.
        let firstPage = landingPage(at: decoration.startY)
        let isFirst = pageIndex == firstPage
        let isLast = isFinal && endY <= pageEnd + 0.001
        let position: BlockDecorationFragmentPosition
        switch (isFirst, isLast) {
        case (true, true): position = .single
        case (true, false): position = .first
        case (false, true): position = .last
        case (false, false): position = .middle
        }

        let document = DocumentRect(rawValue: CGRect(
            x: decoration.step.rect.minX,
            y: fragmentStart,
            width: decoration.step.rect.width,
            height: fragmentEnd - fragmentStart
        ))
        var fragment = FillFragment(
            rect: canvasRect(forDocument: document, pageIndex: pageIndex),
            documentRect: document,
            color: decoration.step.color,
            cornerRadius: decoration.step.cornerRadius,
            borderTop: isFirst ? decoration.step.borderTop : .zero,
            borderBottom: isLast ? decoration.step.borderBottom : .zero,
            borderLeft: decoration.step.borderLeft,
            borderRight: decoration.step.borderRight,
            nodeID: decoration.step.nodeID,
            writingMode: decoration.step.writingMode,
            fragmentPosition: position,
            decorationID: decoration.id,
            followsTextColor: decoration.step.followsTextColor
        )
        fragment.backgroundLayer = decoration.step.backgroundLayer
        fragment.hostDecoration = decoration.step.hostDecoration
        if fragment.backgroundLayer != nil, position != .single {
            // The box as laid out, unbroken, from where its first slice starts.
            let step = decoration.step
            func width(_ edge: BorderEdge) -> CGFloat { edge.isVisible ? edge.width : 0 }
            // The last slice knows where the box ended after the breaks moved what is
            // in it; the others take its height as laid out.
            let height = isLast ? endY - decoration.startY : step.rect.height
            let top = width(step.borderTop), bottom = width(step.borderBottom)
            let left = width(step.borderLeft), right = width(step.borderRight)
            fragment.backgroundArea = canvasRect(forDocument: DocumentRect(rawValue: CGRect(
                x: step.rect.minX + left, y: decoration.startY + top,
                width: step.rect.width - left - right, height: height - top - bottom
            )), pageIndex: pageIndex)
        }
        fragment.paintTransform = pageTransform(
            decoration.step.rotation,
            displacementY: decoration.startY - decoration.step.rect.minY,
            pageIndex: pageIndex
        )
        return fragment
    }

    private mutating func placeImage(_ step: StepImage) -> PageFragments? {
        if isContinuous {
            // Deliberately NO scale-to-fit here. The three replaced-element
            // rules below all exist to make an image fit a PAGE; with no page
            // there is nothing to fit it to, and block layout already resolved
            // the used size against the container width. An image that still
            // overflows overflows — which is what a browser does too.
            var fragment = ImageFragment(
                source: step.source,
                image: step.image,
                sourceRange: step.sourceRange,
                nodeID: step.nodeID,
                linkTarget: step.linkTarget,
                writingMode: step.writingMode,
                rect: canvasRect(forDocument: step.rect, pageIndex: 0),
                documentRect: step.rect,
                alt: step.alt
            )
            fragment.tiling = ObjectFit.tiling(step.objectFit, natural: step.image?.size ?? .zero,
                                               box: fragment.rect.rawValue, writingMode: step.writingMode)
            fragment.paintTransform = pageTransform(step.rotation, displacementY: 0, pageIndex: 0)
            appendToCurrentPage(.image(fragment), lineSerial: step.lineSerial)
            return nil
        }
        discardMarginBeforeChoosingPage(step.rect.minY + flowShift)
        let shiftedY = step.rect.minY + flowShift
        var target = landingPage(at: shiftedY)
        let pageLocalY = shiftedY - CGFloat(target) * pageHeight
        var adjustedDocY = shiftedY
        var adjustedDocRect = step.rect.rawValue
        adjustedDocRect.origin.y = shiftedY

        // Replaced-element pagination (Phase 2C):
        // 1. Fits current page remainder → place.
        // 2. Does not fit remainder but fits a full page → move whole to next.
        // 3. Intrinsic size EXCEEDS a full page → scale to fit (aspect kept),
        //    never split into fragments.
        // 4. The page it starts has nothing on it yet → never moves; scaled into the
        //    room the page has left, below.
        // Cases 2–4 change the block space the image consumes, so all feed
        // `flowShift` — the following content moves with the image.
        let contentWidth = max(1, pageRect.width - contentInsets.left - contentInsets.right)
        // CSS Fragmentation §4.4: no break between a page's start and its first content.
        // Moved, the image leaves behind a page with nothing on it but the space above
        // it — 剑来's full-page maps sit 8pt down, under the body margin, and each one
        // was preceded by a blank page.
        let startsBlankPage = target > currentIndex || !currentPageHasInk
        if startsBlankPage {
            // Case 4: placed after `discardMarginAdjoiningBreak` settles its position.
        } else if step.rect.height <= pageHeight, pageLocalY + step.rect.height > pageHeight + 0.001 {
            // Case 2: move to next page.
            target += 1
            adjustedDocY = CGFloat(target) * pageHeight
            flowShift += adjustedDocY - shiftedY
            adjustedDocRect.origin.y = adjustedDocY
        } else if step.rect.height > pageHeight || step.rect.width > contentWidth {
            // Case 3: scale to fit the full page content area, aspect preserved
            // (a picture that does not fill its box: each side clamped).
            let fitted = ObjectFit.fitted(step.rect.size, width: contentWidth, height: pageHeight,
                                          keepsRatio: step.objectFit == .fill)
            let newW = fitted.width
            let newH = fitted.height
            // Block layout reserved the UNSCALED height; the page consumes only
            // `newH`. Pull the following content up by the difference, or the
            // leftover band becomes an empty page.
            flowShift -= step.rect.height - newH
            // A scaled image that still doesn't fit the CURRENT page's
            // remainder moves to its own page (top-aligned).
            let pageBottom = CGFloat(target + 1) * pageHeight
            if adjustedDocY + newH > pageBottom + 0.001 {
                target += 1
                let movedY = CGFloat(target) * pageHeight
                flowShift += movedY - adjustedDocY
                adjustedDocY = movedY
            }
            adjustedDocRect = CGRect(
                x: step.rect.minX,
                y: adjustedDocY,
                width: newW,
                height: newH
            )
        }
        #if DEBUG
        BrowserLayoutDeviceDiagnostic.summary(
            "\(BrowserLayoutDeviceDiagnostic.prefix) galleryImagePlace "
            + "origDocY=\(String(format: "%.2f", step.rect.minY)) "
            + "adjustedDocY=\(String(format: "%.2f", adjustedDocY)) "
            + "assignedPage=\(target) "
            + "flowShift=\(String(format: "%.2f", flowShift)) "
            + "imageH=\(String(format: "%.2f", step.rect.height)) "
            + "pageH=\(String(format: "%.2f", pageHeight)) "
            + "contentW=\(String(format: "%.2f", max(1, pageRect.width - contentInsets.left - contentInsets.right)))"
        )
        #endif
        let flushed = advanceToPage(target)
        adjustedDocRect.origin.y = discardMarginAdjoiningBreak(adjustedDocY, target: target)
        if startsBlankPage {
            // Case 4: what is left of the page once a margin adjoining the break is gone.
            let room = CGFloat(target + 1) * pageHeight - adjustedDocRect.minY
            if step.rect.width > contentWidth || step.rect.height > room {
                let fitted = ObjectFit.fitted(step.rect.size, width: contentWidth, height: room,
                                              keepsRatio: step.objectFit == .fill)
                flowShift -= step.rect.height - fitted.height
                adjustedDocRect.size = fitted
            }
        }
        // The band of the image's line box below the image (parent strut
        // descent) belongs to the same unsplittable line. Carried past the
        // bottom of this page it made the next page-tall image miss its page,
        // leaving an empty page between gallery images (3 images → 6 pages).
        // Like a margin adjoining an unforced break (§4.2), the part crossing
        // the break is discarded; following content starts at the next page top.
        let spill = adjustedDocRect.maxY + step.trailingLineExtent - CGFloat(target + 1) * pageHeight
        if step.trailingLineExtent > 0, spill > 0.001 {
            flowShift -= min(spill, step.trailingLineExtent)
        }
        let adjustedDoc = DocumentRect(rawValue: adjustedDocRect)
        let canvas = canvasRect(forDocument: adjustedDoc, pageIndex: currentIndex)
        var fragment = ImageFragment(
            source: step.source,
            image: step.image,
            sourceRange: step.sourceRange,
            nodeID: step.nodeID,
            linkTarget: step.linkTarget,
            writingMode: step.writingMode,
            rect: canvas,
            documentRect: step.rect,
            alt: step.alt
        )
        fragment.tiling = ObjectFit.tiling(step.objectFit, natural: step.image?.size ?? .zero,
                                           box: canvas.rawValue, writingMode: step.writingMode)
        fragment.paintTransform = pageTransform(
            step.rotation,
            displacementY: adjustedDocRect.minY - step.rect.minY,
            pageIndex: currentIndex
        )
        appendToCurrentPage(.image(fragment), lineSerial: step.lineSerial)
        return flushed
    }

    private mutating func appendToCurrentPage(_ fragment: Fragment, lineSerial: Int?) {
        currentPage.append(fragment)
        currentPageLineSerials.append(lineSerial)
    }

    // MARK: - 底部對齊

    /// The in-progress page with its leftover space spread over its line gaps:
    /// line k moves down by k × surplus / (lines − 1), so the first line keeps its
    /// place and the last one's ink sits on the content bottom.
    ///
    /// Only for a page a text line overflowed, and only when that line is an
    /// ordinary one — at most twice the last line's box. A taller line (a display
    /// heading, a line carrying a tall inline image) can leave most of the page
    /// empty, and spreading that would tear the page apart. legado has no break
    /// reason and guesses from the leftover's size instead, which leaves every page
    /// that ends at a paragraph with wide spacing unaligned. Like legado, a page
    /// ending in a block image keeps its positions.
    ///
    /// Shifting the fragments here, before the page exists, keeps every consumer on
    /// one geometry: drawing, hit-testing, selection, links and highlights are all
    /// derived from the page's fragments. `documentRect` is left alone; it is the
    /// unpaginated flow position and nothing paints from it.
    private func bottomJustifiedCurrentPage(overflowLineHeight: CGFloat) -> [Fragment] {
        var lineOrdinal: [Int: Int] = [:]
        var lineSerials: [Int] = []
        for case let serial? in currentPageLineSerials where lineOrdinal[serial] == nil {
            lineOrdinal[serial] = lineSerials.count
            lineSerials.append(serial)
        }
        guard lineSerials.count > 1, let lastSerial = lineSerials.last,
              !blockImageLineSerials.contains(lastSerial) else { return currentPage }

        let lastLine = lineSerials.count - 1
        var lineTops = [CGFloat](repeating: .greatestFiniteMagnitude, count: lineSerials.count)
        var lineBottoms = [CGFloat](repeating: -.greatestFiniteMagnitude, count: lineSerials.count)
        var lastLineInkBottom = -CGFloat.greatestFiniteMagnitude
        for (index, fragment) in currentPage.enumerated() {
            guard let serial = currentPageLineSerials[index], let line = lineOrdinal[serial] else { continue }
            let bounds = Self.bounds(of: fragment)
            lineTops[line] = min(lineTops[line], bounds.minY)
            lineBottoms[line] = max(lineBottoms[line], bounds.maxY)
            if line == lastLine, let ink = Self.inkBottom(of: fragment) {
                lastLineInkBottom = max(lastLineInkBottom, ink)
            }
        }
        guard lastLineInkBottom > -.greatestFiniteMagnitude,
              overflowLineHeight <= 2 * (lineBottoms[lastLine] - lineTops[lastLine]) else { return currentPage }

        let contentBottom = contentInsets.top + pageHeight
        let surplus = contentBottom - lastLineInkBottom
        guard surplus > 0.5 else { return currentPage }
        // A box that opens below the last line (its top fits, its first line was
        // pushed) occupies the leftover space already: the lines may not move into it.
        let boxOpensBelowLastLine = currentPage.indices.contains { index in
            guard currentPageLineSerials[index] == nil, case .fill(let fill) = currentPage[index] else { return false }
            return fill.rect.minY >= lineBottoms[lastLine] - 0.5
        }
        guard !boxOpensBelowLastLine else { return currentPage }
        let step = surplus / CGFloat(lastLine)

        return currentPage.enumerated().map { index, fragment in
            if let serial = currentPageLineSerials[index], let line = lineOrdinal[serial] {
                let dy = step * CGFloat(line)
                // An inline-block taller than a page moves with its line, but
                // the slice running on past this page keeps its end on the
                // content bottom, like a block decoration's.
                if case .fill(let fill) = fragment,
                   fill.fragmentPosition == .first || fill.fragmentPosition == .middle {
                    var rect = fill.rect.rawValue
                    rect.origin.y += dy
                    rect.size.height = max(0, rect.height - dy)
                    return .fill(fill.with(rect: PageLocalRect(rawValue: rect)))
                }
                return Self.offset(fragment, dy: dy)
            }
            // A block decoration spans lines: its top follows the first line it
            // holds and its bottom the last; a slice running on past this page
            // already ends at the content bottom and stays there. One holding no
            // line (a rule between paragraphs) moves whole with the line below it.
            guard case .fill(let fill) = fragment else { return fragment }
            guard let firstHeld = lineTops.firstIndex(where: { $0 >= fill.rect.minY - 0.5 }) else { return fragment }
            let lastHeld = max(firstHeld, lineBottoms.lastIndex { $0 <= fill.rect.maxY + 0.5 } ?? firstHeld)
            let minY = fill.rect.minY + step * CGFloat(firstHeld)
            let maxY = fill.rect.maxY >= contentBottom - 0.5
                ? fill.rect.maxY
                : fill.rect.maxY + step * CGFloat(lastHeld)
            var rect = fill.rect.rawValue
            rect.origin.y = minY
            rect.size.height = max(0, maxY - minY)
            return .fill(fill.with(rect: PageLocalRect(rawValue: rect)))
        }
    }

    private static func bounds(of fragment: Fragment) -> CGRect {
        switch fragment {
        case .text(let text): return text.rect.rawValue
        case .fill(let fill): return fill.rect.rawValue
        case .image(let image): return image.rect.rawValue
        case .group(let children):
            return children.reduce(CGRect.null) { $0.union(bounds(of: $1)) }
        }
    }

    /// Where the fragment's glyphs end: the baseline plus the line's descent, not
    /// the line box, whose bottom carries the reader's line spacing.
    private static func inkBottom(of fragment: Fragment) -> CGFloat? {
        switch fragment {
        case .text(let text):
            guard let line = text.ctLine else { return text.rect.maxY }
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, nil, &descent, nil)
            return text.baselineY + descent
        case .image(let image):
            return image.rect.maxY
        case .fill:
            return nil
        case .group(let children):
            return children.compactMap { inkBottom(of: $0) }.max()
        }
    }

    private static func offset(_ fragment: Fragment, dy: CGFloat) -> Fragment {
        guard dy != 0 else { return fragment }
        switch fragment {
        case .text(let text): return .text(text.offsetBy(dy: dy))
        case .fill(let fill):
            return .fill(fill.with(rect: PageLocalRect(rawValue: fill.rect.rawValue.offsetBy(dx: 0, dy: dy))))
        case .image(let image): return .image(image.offsetBy(dy: dy))
        case .group(let children): return .group(children.map { offset($0, dy: dy) })
        }
    }

    /// Where the first line of the box at `index` ends, when the box keeps its block-start
    /// border and padding with that line: no break falls between a box's content edge and
    /// its first line (CSS Fragmentation §4.1), so a box whose first line does not fit
    /// under its top goes to the next page whole, as WebKit gives the box the line's
    /// pagination strut (`RenderBlockFlow::adjustLinePositionForPagination`). A table
    /// cell, a box out of the flow or in one, an inline-block's content, a box beside
    /// others and the walk gathered over overflow (placed by position, not in order) keep
    /// their own breaking, and so does a first line pushed below its box's content edge
    /// by a float: that room belongs to the float, which stays on the page.
    @inline(never)
    private func firstLineKeep(at index: Int) -> CGFloat? {
        guard !isContinuous, sideBySide == nil, besideFloat == nil, overflowEnd == nil else { return nil }
        let frame = stack[index]
        guard let line = frame.box.lines.first, line.top < 0.5, frame.sharedLineSerial == nil, !frame.isRoot,
              !stack[...index].contains(where: { $0.box.isOutOfFlow || $0.box.style.display == .tableCell })
        else { return nil }
        return frame.contentOrigin.y + line.top + line.height
    }

    /// The reader's paragraph spacing at the bottom of the box at `index`: under its own
    /// last line, with no padding or border after it, or the spacing its last in-flow child
    /// ends with when the box ends there too (a blockquote around a letter's last line). It
    /// is laid out inside the box, so the box's background covers it, but it is a gap
    /// between paragraphs, like the margin it joins. 0 for a box whose height is its own.
    @inline(never)
    private func trailingGap(at index: Int) -> CGFloat {
        let frame = stack[index]
        let box = frame.box
        // As tall as its content: no height of its own, nor a limit that held it.
        guard (box.styleHeight == .auto || box.styleHeight.containsPercentage), !box.heightHeldByMaximum,
              LogicalGeometry.blockEnd(edge: box.padding, mode: writingMode)
                + LogicalGeometry.blockEnd(edge: box.borders, mode: writingMode) == 0 else { return 0 }
        let boxEnd = frame.borderY + box.frame.height
        guard !box.lines.isEmpty else {
            guard let last = frame.lastChildGap, abs(last.end - boxEnd) < 0.01 else { return 0 }
            return last.gap
        }
        // Right under its last line: a box stretched further (`min-height`) ends with that
        // height, not with spacing.
        var bottom: CGFloat = 0
        var top: CGFloat = 0
        for line in box.lines {
            bottom = max(bottom, line.top + line.height)
            top = min(top, line.top)
        }
        let gap = box.styleParagraphSpacing
        return abs(frame.contentOrigin.y + bottom - top + gap - boxEnd) < 0.5 ? gap : 0
    }

    /// The part of the box at `index`'s paragraph spacing (`trailingGap`) that an unforced
    /// break falling in it discards, as it does a margin (CSS Fragmentation §5.2): all of
    /// it, on pages, for a box in the flow the cursor follows. A float, a positioned box,
    /// boxes beside others or beside a float, and the walk gathered over overflow keep their
    /// own breaking. Decided once per box (`BoxFrame.settledGap`).
    @inline(never)
    private mutating func discardableGap(at index: Int) -> CGFloat {
        if let settled = stack[index].settledGap { return settled }
        var discardable: CGFloat = 0
        let frame = stack[index]
        if !isContinuous, sideBySide == nil, besideFloat == nil, overflowEnd == nil,
           !frame.box.isFloated, !frame.box.isAbsolutelyPositioned {
            if frame.box.lines.isEmpty {
                if let last = frame.lastChildGap, trailingGap(at: index) > 0 { discardable = last.discardable }
            } else {
                discardable = trailingGap(at: index)
            }
        }
        stack[index].settledGap = discardable
        return discardable
    }

    private static func makeFrame(_ box: BlockBox, contentOrigin: CGPoint, parentRotation: PaintTransform? = nil) -> BoxFrame {
        let borderX = contentOrigin.x - box.borders.left - box.padding.left
        let borderY = contentOrigin.y - box.borders.top - box.padding.top
        var rotation = parentRotation
        if let degrees = box.style.transformRotate {
            let own = PaintTransform(
                rotatingDegrees: degrees,
                about: CGPoint(
                    x: borderX + box.frame.width / 2,
                    y: borderY + box.frame.height / 2
                )
            )
            rotation = rotation.map { own.concatenating($0) } ?? own
        }
        return BoxFrame(
            box: box,
            contentOrigin: contentOrigin,
            borderX: borderX,
            borderY: borderY,
            rotation: rotation
        )
    }
}

/// Batch pagination: runs the walker to completion. Geometry is identical to
/// incremental layout by construction (same walker).
enum PageFragmentation {

    static func fragment(
        box: BlockBox,
        pageSize: CGSize,
        writingMode: ReaderWritingMode = .horizontal,
        contentInsets: PlatformEdgeInsets = .zero,
        bottomJustify: Bool = false,
        honorsPageBreaks: Bool = false
    ) -> [PageFragments] {
        var walker = PageWalker(
            box: box, pageSize: pageSize, writingMode: writingMode,
            contentInsets: contentInsets, bottomJustify: bottomJustify,
            honorsPageBreaks: honorsPageBreaks
        )
        while walker.layoutNextPage() != nil {}
        return walker.completedPages
    }
}

// MARK: - Page-local moves (底部對齊)

extension TextFragment {
    func offsetBy(dy: CGFloat) -> TextFragment {
        var moved = TextFragment(
            sourceRange: sourceRange,
            nodeID: nodeID,
            linkTarget: linkTarget,
            writingMode: writingMode,
            rect: PageLocalRect(rawValue: rect.rawValue.offsetBy(dx: 0, dy: dy)),
            documentRect: documentRect,
            baselineY: baselineY + dy,
            font: font,
            color: color,
            ctLine: ctLine,
            sourceMapping: sourceMapping,
            renderedTextOverride: renderedTextOverride
        )
        moved.combinedUpright = combinedUpright.map {
            $0.rect.isNull ? $0 : CombinedUprightColumn(rect: $0.rect.offsetBy(dx: 0, dy: dy))
        }
        moved.isListCounter = isListCounter
        moved.isAddedContent = isAddedContent
        moved.textDecorations = textDecorations
        moved.textEmphasis = textEmphasis
        moved.paintTransform = paintTransform?.offsetBy(dx: 0, dy: dy)
        return moved
    }
}

extension ImageFragment {
    func offsetBy(dy: CGFloat) -> ImageFragment {
        var moved = ImageFragment(
            source: source,
            image: image,
            sourceRange: sourceRange,
            nodeID: nodeID,
            linkTarget: linkTarget,
            writingMode: writingMode,
            rect: PageLocalRect(rawValue: rect.rawValue.offsetBy(dx: 0, dy: dy)),
            documentRect: documentRect,
            alt: alt,
            isBackgroundPaint: isBackgroundPaint
        )
        moved.paintTransform = paintTransform?.offsetBy(dx: 0, dy: dy)
        moved.tiling = tiling?.offsetBy(dx: 0, dy: dy)
        return moved
    }
}

extension FillFragment {
    func with(rect: PageLocalRect) -> FillFragment {
        var moved = FillFragment(
            rect: rect,
            documentRect: documentRect,
            color: color,
            cornerRadius: cornerRadius,
            borderTop: borderTop,
            borderBottom: borderBottom,
            borderLeft: borderLeft,
            borderRight: borderRight,
            nodeID: nodeID,
            writingMode: writingMode,
            fragmentPosition: fragmentPosition,
            decorationID: decorationID,
            isBackgroundPaint: isBackgroundPaint,
            followsTextColor: followsTextColor
        )
        moved.paintTransform = paintTransform?.offsetBy(dx: 0, dy: rect.rawValue.minY - self.rect.rawValue.minY)
        moved.backgroundLayer = backgroundLayer
        moved.hostDecoration = hostDecoration
        moved.backgroundArea = backgroundArea.map {
            PageLocalRect(rawValue: $0.rawValue.offsetBy(dx: 0, dy: rect.rawValue.minY - self.rect.rawValue.minY))
        }
        return moved
    }
}

extension PageWalker.Step {
    /// Where the step starts down the document; a box's end is where it ends.
    var blockStart: CGFloat {
        switch self {
        case .inlineLineStart(let line): return line.placementRect.minY
        case .monolith(let box): return box.marginRect.minY
        case .fill(let fill): return fill.rect.minY
        case .fillEnd(let end): return end.originalEndY
        case .text(let text): return text.rect.minY
        case .ruby(let ruby): return ruby.placementRect.minY
        case .image(let image): return image.rect.minY
        }
    }

    /// Where the step ends down the document when pagination places it as one
    /// piece — a line box, a picture with the rest of its line, an inline-block's
    /// line — and nil for what is placed with the piece it belongs to, or (a
    /// float taller than a page) is not placed whole.
    var pieceEnd: CGFloat? {
        switch self {
        case .inlineLineStart(let line): return line.placementRect.maxY
        case .image(let image): return image.rect.maxY + image.trailingLineExtent
        case .ruby(let ruby): return ruby.placementRect.maxY
        case .monolith(let box): return box.marginRect.height > 0 && !box.isFloatTallerThanPage ? box.marginRect.maxY : nil
        case .fill, .fillEnd, .text: return nil
        }
    }

    /// Whether placing the step takes an author break noted before it (`place`): anything but
    /// a box's end, which the content before the break draws, and the background of a box
    /// with no extent, which draws nothing.
    var takesForcedBreak: Bool {
        switch self {
        case .fillEnd: return false
        case .fill(let fill): return fill.rect.height > 0
        default: return true
        }
    }

    /// The line box the step belongs to, when it is part of one.
    var lineSerial: Int? {
        switch self {
        case .inlineLineStart(let line): return line.lineSerial
        case .fill(let fill): return fill.lineSerial
        case .text(let text): return text.lineSerial
        case .ruby(let ruby): return ruby.lineSerial
        case .image(let image): return image.lineSerial
        case .monolith, .fillEnd: return nil
        }
    }
}
