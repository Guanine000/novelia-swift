import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// One node of the computed-style tree. DOM identity is a copied value snapshot;
/// frontend-owned SwiftSoup/Lexbor nodes never cross this boundary.
final class ComputedStyleNode {
    let tag: String
    let semanticElement: HTMLDOMElementSnapshot?
    /// Source-compatibility spelling for diagnostics being migrated during the
    /// frontend cutover. Its type is still the neutral value snapshot.
    var element: HTMLDOMElementSnapshot? { semanticElement }
    let style: ComputedStyle
    let children: [StyleTreeChild]
    /// Stable identity assigned by `ComputedStyleTreeBuilder` (document order).
    /// Fragments carry it so a rendered character can be traced back to its DOM node.
    let nodeID: Int
    /// Resolved href from the nearest ancestor `<a>` (nil when not inside a link).
    let linkTarget: String?
    /// This element's own `id` attribute (anchor target), nil when absent.
    let anchorID: String?
    /// The number this list item counts as (HTML ordinal value), set by
    /// `ListItemOrdinals.assign` once `buildTree` has the whole tree; nil for
    /// anything that is not a list item. Not inherited. The stages after the
    /// cascade rebuild nodes (`LogicalFlow.styleTree` rebuilds every node of a
    /// vertical chapter), so every copy of a node must pass it on.
    var listItemOrdinal: Int?
    init(
        tag: String,
        semanticElement: HTMLDOMElementSnapshot?,
        style: ComputedStyle,
        children: [StyleTreeChild],
        nodeID: Int,
        linkTarget: String?,
        anchorID: String?,
        listItemOrdinal: Int? = nil
    ) {
        self.tag = tag
        self.semanticElement = semanticElement
        self.style = style
        self.children = children
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.anchorID = anchorID
        self.listItemOrdinal = listItemOrdinal
    }

    convenience init(
        tag: String,
        element: HTMLDOMElementSnapshot?,
        style: ComputedStyle,
        children: [StyleTreeChild],
        nodeID: Int,
        linkTarget: String?,
        anchorID: String?
    ) {
        self.init(
            tag: tag,
            semanticElement: element,
            style: style,
            children: children,
            nodeID: nodeID,
            linkTarget: linkTarget,
            anchorID: anchorID
        )
    }
}

enum StyleTreeChild {
    case element(ComputedStyleNode)
    case text(String)
}

/// Reader-provided configuration that feeds computed styles: the root font size
/// (rem base), the fallback text/background colors, and the config font family
/// list. Layout stages read `renderWidth`/`renderHeight`/`contentInsets`.
/// A rewrite of a chapter's text before layout: the reader's 繁簡轉換.
///
/// `convert` gets the body's text in one call: the text of each paragraph, forced line or
/// other block, joined across inline elements so a conversion reads context (`复<b>制</b>`
/// is one word), with a line feed between one and the next; a ruby annotation is one of
/// its own and leaves its base text joined. The result is cut back into the text nodes.
/// Every character must keep its UTF-16 width: reading positions, anchors and highlights
/// are offsets into the text as written. A result of another length lays the chapter out
/// as written and reports it through `BrowserLayoutConfig.onDiagnostic`.
public struct BrowserTextConversion {
    /// Names what `convert` does. A chapter evaluated under one conversion is reused only
    /// for a configuration with a conversion of the same identifier
    /// (`BrowserChapterEvaluation.accepts(_:)`): the closure itself cannot be compared.
    public var identifier: String
    public var convert: (String) -> String

    public init(identifier: String, convert: @escaping (String) -> String) {
        self.identifier = identifier
        self.convert = convert
    }

    /// The text nodes under `root` that `convert` reads as one, in document order: each run
    /// is a paragraph's, a forced line's or another block's text, joined across the inline
    /// elements in it, and `convert` gets the runs joined with a line feed between one and
    /// the next. Elements are told apart by tag, not by computed display (the cascade has not
    /// run): `<p>恢复</p><p>制度</p>` is two runs, `复<b>制</b>` one, and a `rt` or `rp` is a
    /// run of its own that leaves its base text joined. No run is empty; one may be all white
    /// space.
    ///
    /// For a client that rewrites a chapter's text itself, across the same context: replace
    /// rules over the text a conversion reads, written back into these nodes.
    public static func textRuns(under root: Element) -> [[TextNode]] {
        var runs: [[TextNode]] = [[]]
        var current = 0
        func startRun() { runs.append([]); current = runs.count - 1 }
        func collect(_ element: Element) {
            for node in element.getChildNodes() {
                if let text = node as? TextNode {
                    runs[current].append(text)
                    continue
                }
                guard let child = node as? Element else { continue }
                let tag = child.tagName().lowercased()
                if tag == "rt" || tag == "rp" {
                    // An annotation reads alone; the base text either side runs on.
                    let base = current
                    startRun()
                    collect(child)
                    current = base
                } else if textRunElements.contains(tag) {
                    collect(child)
                } else {
                    startRun()
                    collect(child)
                    startRun()
                }
            }
        }
        collect(root)
        runs.removeAll { $0.isEmpty }
        return runs
    }

    /// Elements whose text runs on with the text around them (`textRuns(under:)`). Any other
    /// element, a forced break or a picture among them, ends a run.
    private static let textRunElements: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn", "em", "font", "i",
        "ins", "kbd", "mark", "nobr", "q", "rb", "ruby", "s", "samp", "small", "span", "strike",
        "strong", "sub", "sup", "time", "tt", "u", "var",
    ]
}

public struct BrowserLayoutConfig {
    public var renderWidth: CGFloat = 320     // body containing-block width (reader content width)
    public var renderHeight: CGFloat = 480    // page content height before page margins apply
    public var rootFontSize: CGFloat = 17
    public var fontFamilies: [String] = []
    public var textColor: PlatformColor = .black
    public var backgroundColor: PlatformColor = .white
    public var contentInsets: PlatformEdgeInsets = .zero   // page margins from reader settings
    /// What `@media` queries are asked about: the page, margins included, as
    /// a CSS viewport, with the light appearance — the reader's theme, not
    /// the book's dark palette, colours a page.
    var mediaEnvironment: CSSMediaEnvironment {
        CSSMediaEnvironment(viewportWidth: renderWidth + contentInsets.left + contentInsets.right,
                            viewportHeight: renderHeight + contentInsets.top + contentInsets.bottom)
    }
    /// The viewport `vw` and `vh` resolve against while the box tree is built, on the axes
    /// layout runs on (transposed in vertical text, as the style tree is): what
    /// `BrowserLayoutDocument` lays the chapter out in. nil leaves them unresolved.
    var layoutViewport: CGSize? = nil
    /// `length` resolved as the box tree is built: the root's font size, `layoutViewport`.
    func resolve(_ length: CSSLength, emBase: CGFloat, percentBase: CGFloat) -> CGFloat? {
        CSSLengthResolver.resolve(length, emBase: emBase, remBase: rootFontSize, percentBase: percentBase,
                                  viewportHeight: layoutViewport?.height, viewportWidth: layoutViewport?.width)
    }
    public var lineHeight: CGFloat? = nil     // reader default multiplier (author CSS takes precedence)
    public var lineSpacing: CGFloat = 0
    public var paragraphSpacing: CGFloat = 0
    public var letterSpacing: CGFloat = 0
    /// Counts `letterSpacing` in a `text-indent` of characters: each `em` (or `rem`) of a
    /// positive indent, the book's or the host's, takes the spacing of a character with it,
    /// so an indent of two characters stays on the grid of the lines below. Where the author
    /// sets a `letter-spacing` of its own, a hanging (negative) indent, and px and percentage
    /// indents are laid out as written. Off by default: CSS adds nothing to an `em`.
    public var letterSpacesTextIndent: Bool = false
    public var isBold: Bool = false
    /// Reader default; an authored text-align declaration still wins in the cascade.
    public var defaultTextAlignment: NSTextAlignment = .natural
    /// Optional consumer text attributes, applied before shaping without changing UTF-16 content.
    public var textTransform: ((NSMutableAttributedString) -> Void)? = nil
    /// Rewrites the chapter's text as the reader shows it (繁簡轉換); `nil` lays it out as
    /// written. Footnotes shown in place are converted with it too.
    public var textConversion: BrowserTextConversion? = nil
    /// Splits and restyles paragraphs (`BrowserParagraph`) after the box tree is built: asked
    /// once per layout with every paragraph of the chapter, in order. Horizontal writing
    /// only. Not a cascade input: an evaluation rebound to a configuration with another
    /// segmenter builds its boxes again.
    public var paragraphSegmenter: (([BrowserParagraph]) -> [BrowserParagraphSegmentation])? = nil
    /// Text laid out with the chapter's own (`BrowserTextSupplement`), a translation say: asked
    /// once per layout with every unit of the chapter's text (`BrowserTextUnit`), in order,
    /// after `paragraphSegmenter` has split its paragraphs. A second answer for a unit is
    /// reported through `onDiagnostic` and ignored. With none, nothing is offered and the
    /// chapter is laid out as it was. Not a cascade input: an evaluation rebound to a
    /// configuration with another supplier builds its boxes again.
    public var textSupplements: (([BrowserTextUnit]) -> [BrowserTextSupplement])? = nil
    /// Opt-in local diagnostic sink. Contains CSS/geometry metadata, never chapter text.
    public var onDiagnostic: ((CSSFrontendDiagnostic) -> Void)? = nil
    /// CSS font-family resolver (embedded @font-face families). nil → UIFont(name:).
    public var fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?
    /// Explicit document writing mode. Vertical-rl currently accepts normal-flow
    /// text and the shared ruby subset; capability checks report exclusions.
    public var writingMode: ReaderWritingMode = .horizontal
    /// How CJK text is set: where punctuation sits and how much of it squeezes,
    /// and which fonts draw Han and kana. The host decides it from the script of
    /// the text; nil leaves CJK text to the fonts' own defaults.
    public var cjkTypographyStyle: CJKTypographyStyle? = nil
    /// 底部對齊 (legado `textBottomJustify`): a page that ends because its next
    /// text line no longer fits spreads the space left below its last line evenly
    /// over its line gaps, so the last line sits on the content bottom. Paged
    /// horizontal layout only; scroll layout and vertical writing ignore it.
    public var bottomJustify: Bool = false
    /// A title page (Aozora Bunko's ページの左右中央): when the whole chapter fits on one
    /// page, the page centres it in the block axis, top to bottom in horizontal writing
    /// and right to left in vertical writing. Lines keep their inline positions. A
    /// chapter longer than a page lays out as without it. Paged layout only; scroll
    /// layout ignores it. Geometry, not a cascade input.
    public var centersSinglePage: Bool = false
    /// Author page breaks (`break-before: page`, `break-after: page` and the CSS 2.1
    /// `page-break-before: always`, `page-break-after: always`): a box that asks for one before
    /// it, or that follows one that asks for one after it, starts a new page when content is on
    /// the page before it, its own block-start margin kept above it (CSS Fragmentation §5.2)
    /// while the box still starts on that page. A break never ends a page with nothing on it:
    /// one before the chapter's first content, after another break or at its end ends no page.
    /// Only in the flow of the page: not in a float, a positioned box, a flex container, a
    /// table or an inline-block. Paged layout only; scroll layout ignores it. A chapter a break
    /// divides is longer than a page to `centersSinglePage`. Off, the properties are read and
    /// laid out as nothing. Geometry, not a cascade input.
    public var honorsPageBreaks: Bool = false
    /// What the host draws into pictures before layout (`BrowserExternalEmbedKind`):
    /// admission accepts a chapter with these, and the chapter's evaluation lists each
    /// one to draw (`BrowserChapterEvaluation.externalRenderRequests`). Empty turns
    /// such chapters away. A cascade input: it decides what the style tree lays out.
    public var supportedExternalEmbeds: Set<BrowserExternalEmbedKind> = []
    /// What the host plays when the reader taps its card (`EPUBMediaAttachment`):
    /// admission accepts an `audio` with controls only with `.audio`, and a frame
    /// with a web page only with `.webPage`; a frame whose `src` is a video file
    /// needs `.video`. A frame of anything else is an empty box, and `object`,
    /// `embed` and `canvas` need nothing from the host (`EmbeddedContent`). A
    /// cascade input: it decides which elements become cards.
    public var supportedMediaKinds: Set<EPUBMediaKind> = [.video]
    public init(
        renderWidth: CGFloat = 320,
        renderHeight: CGFloat = 480,
        rootFontSize: CGFloat = 17,
        fontFamilies: [String] = [],
        textColor: PlatformColor = .black,
        backgroundColor: PlatformColor = .white,
        contentInsets: PlatformEdgeInsets = PlatformEdgeInsets(),
        lineHeight: CGFloat? = nil,
        lineSpacing: CGFloat = 0,
        paragraphSpacing: CGFloat = 0,
        letterSpacing: CGFloat = 0,
        isBold: Bool = false,
        defaultTextAlignment: NSTextAlignment = .natural,
        textTransform: ((NSMutableAttributedString) -> Void)? = nil,
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil,
        writingMode: ReaderWritingMode = .horizontal,
        cjkTypographyStyle: CJKTypographyStyle? = nil,
        bottomJustify: Bool = false,
        centersSinglePage: Bool = false,
        honorsPageBreaks: Bool = false,
        onDiagnostic: ((CSSFrontendDiagnostic) -> Void)? = nil
    ) {
        self.renderWidth = renderWidth
        self.renderHeight = renderHeight
        self.rootFontSize = rootFontSize
        self.fontFamilies = fontFamilies
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.contentInsets = contentInsets
        self.lineHeight = lineHeight
        self.lineSpacing = lineSpacing
        self.paragraphSpacing = paragraphSpacing
        self.letterSpacing = letterSpacing
        self.isBold = isBold
        self.defaultTextAlignment = defaultTextAlignment
        self.textTransform = textTransform
        self.fontResolver = fontResolver
        self.writingMode = writingMode
        self.cjkTypographyStyle = cjkTypographyStyle
        self.bottomJustify = bottomJustify
        self.centersSinglePage = centersSinglePage
        self.honorsPageBreaks = honorsPageBreaks
        self.onDiagnostic = onDiagnostic
    }

    /// Whether the paged walker applies 底部對齊. The walker runs in logical
    /// coordinates, so the writing mode is decided here.
    var pagesBottomJustify: Bool {
        bottomJustify && writingMode == .horizontal
    }
}

/// Turns the DOM `<body>` subtree + CSS rule list into a `ComputedStyleNode`
/// tree. Reruns the full cascade per element, mirroring the proven order in
/// `HTMLAttributedStringBuilder.resolvedStyle`:
/// base(inheritance+UA) → the host's user rules → presentational hints → normal author
/// rules → normal inline → important author rules → important inline. Selector matching reuses the existing
/// `CSSParser`/`CSSSelector` so behavior stays identical to the legacy renderer.
final class ComputedStyleTreeBuilder {

    private let rules: [CSSRule]
    private let firstLetterRules: [CSSRule]
    /// The host's user stylesheet (`CSSFrontendInput.userStylesheet`): normal declarations
    /// between the UA's and the presentational hints.
    private let userRules: [CSSRule]
    private var rootFontSize: CGFloat
    private let textColor: PlatformColor
    private let backgroundColor: PlatformColor
    private let configFontFamilies: [String]
    private let readerLineHeightMultiple: CGFloat?
    private let readerConfig: BrowserLayoutConfig
    private var nextNodeID = 1

    /// Admission reads which rules matched at least one element. The cascade already
    /// matches every rule against every element it styles, so it records the hits
    /// here instead of the scanner matching the whole document a second time.
    /// Elements the cascade never styles (the `<head>` subtree, descendants of a
    /// hidden element) are not in `styledElements`; admission matches those itself.
    private(set) var matchedRuleIndices: Set<Int> = []
    private(set) var styledElements: Set<ObjectIdentifier> = []
    /// The `<html>` element's style when it gives itself a box (`RootElementBox`),
    /// after `buildTree`. The tree's root is `<body>`.
    private(set) var rootElementStyle: [ComputedStyle] = []
    /// The MathML and vector svg elements the tree holds, by node, with their markup:
    /// the DOM is gone by the time layout replaces them with the host's pictures.
    private(set) var externalEmbedSources: [Int: ExternalEmbedSource] = [:]
    /// Each body text node's text after `BrowserLayoutConfig.textConversion`, by node;
    /// empty without a conversion.
    private var convertedText: [ObjectIdentifier: String] = [:]

    init(rules: [CSSRule], config: BrowserLayoutConfig, firstLetterRules: [CSSRule] = [], userRules: [CSSRule] = []) {
        self.firstLetterRules = firstLetterRules
        self.userRules = userRules
        self.readerConfig = config
        self.rules = rules
        self.rootFontSize = config.rootFontSize
        self.textColor = config.textColor
        self.backgroundColor = config.backgroundColor
        self.configFontFamilies = config.fontFamilies
        self.readerLineHeightMultiple = config.lineHeight
    }

    func buildTree(body: Element) -> ComputedStyleNode {
        convertText(under: body)
        // The root body element goes through the SAME cascade as every other
        // element (author rules like `body { margin: 0 }` must apply).
        var defaultParent = ComputedStyle(
            fontSize: rootFontSize,
            fontFamilies: configFontFamilies,
            color: textColor,
            backgroundColor: backgroundColor,
            textAlign: readerConfig.defaultTextAlignment
        )
        // 行距. `BrowserLayoutConfig.lineHeight` was set from the reader
        // setting and then read by nobody, so the slider moved and the page did
        // not. Seeded as an inherited MULTIPLIER, not an absolute length: that
        // is what an unitless CSS `line-height` means, so a heading at a larger
        // font size scales with it, and any author `line-height` still wins on
        // the element that declares it.
        if let readerLineHeightMultiple, readerLineHeightMultiple > 0 {
            defaultParent.lineHeightMultiplier = readerLineHeightMultiple
            defaultParent.lineHeight = max(0, rootFontSize * readerLineHeightMultiple)
        }
        defaultParent.configLineSpacing = max(0, readerConfig.lineSpacing)
        defaultParent.configParagraphSpacing = max(0, readerConfig.paragraphSpacing)
        defaultParent.configLetterSpacing = readerConfig.letterSpacing
        defaultParent.configBold = readerConfig.isBold
        if let html = body.parent(), html.tagName().lowercased() == "html" {
            defaultParent = resolvedStyle(for: html, semanticElement: SwiftSoupHTMLSemanticAdapter.snapshot(html), parent: defaultParent, parentElement: html.parent())
            rootFontSize = defaultParent.fontSize
            rootElementStyle = RootElementBox.hasBox(defaultParent) || RootElementBox.hasBackground(defaultParent)
                ? [defaultParent] : []
        }
        let bodySemantic = SwiftSoupHTMLSemanticAdapter.snapshot(body)
        let bodyStyle = resolvedStyle(
            for: body,
            semanticElement: bodySemantic,
            parent: defaultParent,
            parentElement: body.parent()
        )
        // The root is built as a block whatever its display (`BoxTreeBuilder.buildBlock`), so
        // what it holds is wrapped as a block's content is: a table part in it gets the
        // anonymous table around it (`wrappingStrayTableContent`). Admission reports a root
        // of a table role (`TableSupport.validate`).
        var contentParent = bodyStyle
        let tableRoles: [CSSDisplay] = [.table, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow,
                                        .tableCell, .tableCaption, .tableColumn, .tableColumnGroup]
        if tableRoles.contains(bodyStyle.display) || bodyStyle.isInlineTable {
            contentParent.display = .block
            contentParent.isInlineTable = false
        }
        let root = ComputedStyleNode(
            tag: "body", semanticElement: bodySemantic, style: bodyStyle,
            children: children(of: body, path: bodySemantic.semanticPath, parentStyle: contentParent, parentElement: body,
                               inheritedLink: nil),
            nodeID: nextNodeID,
            linkTarget: nil,
            anchorID: linkAnchorID(of: bodySemantic)
        )
        nextNodeID += 1
        ListItemOrdinals.assign(in: root)
        return root
    }

    /// Runs `textConversion` once over the body's text (`convertedText`), in the runs
    /// `BrowserTextConversion.textRuns(under:)` gives. By tag, not by computed display: the
    /// cascade has not run yet, and a phrase read in two parts only loses its context.
    private func convertText(under body: Element) {
        guard let conversion = readerConfig.textConversion else { return }
        let runs = BrowserTextConversion.textRuns(under: body)
        let originals = runs.map { $0.map { $0.getWholeText() as NSString } }
        let joined = originals.map { $0.map { $0 as String }.joined() }.joined(separator: "\n")
        let length = (joined as NSString).length
        guard length > 0 else { return }
        let converted = conversion.convert(joined) as NSString
        guard converted.length == length else {
            readerConfig.onDiagnostic?(CSSFrontendDiagnostic(
                stage: .ingestion, stylesheet: nil, semanticPath: nil, property: nil,
                message: "textConversion returned \(converted.length) UTF-16 units for \(length); laid out as written"))
            return
        }
        // Spaces collapse before layout: one that appears or goes (a full-width space made a
        // space) would move every offset after it, though the length held.
        func collapsible(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0C || unit == 0x0D }
        guard !zip(joined.utf16, (converted as String).utf16).contains(where: { collapsible($0) != collapsible($1) }) else {
            readerConfig.onDiagnostic?(CSSFrontendDiagnostic(
                stage: .ingestion, stylesheet: nil, semanticPath: nil, property: nil,
                message: "textConversion moved the text's spaces; laid out as written"))
            return
        }
        var location = 0
        for (nodes, texts) in zip(runs, originals) {
            for (node, original) in zip(nodes, texts) {
                convertedText[ObjectIdentifier(node)] = converted.substring(
                    with: NSRange(location: location, length: original.length))
                location += original.length
            }
            location += 1  // the line feed between runs
        }
    }

    // MARK: - Children

    /// `path` is `element`'s semantic path.
    private func children(
        of element: Element,
        path: String,
        parentStyle: ComputedStyle,
        parentElement: Element,
        inheritedLink: String?
    ) -> [StyleTreeChild] {
        var result: [StyleTreeChild] = []
        var elementIndex = 0
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                result.append(.text(convertedText[ObjectIdentifier(text)] ?? text.getWholeText()))
            } else if let child = node as? Element {
                let semanticElement = SwiftSoupHTMLSemanticAdapter.snapshot(child, parentPath: path,
                                                                            siblingIndex: elementIndex)
                elementIndex += 1
                let style = FlexSupport.itemStyle(resolvedStyle(
                    for: child,
                    semanticElement: semanticElement,
                    parent: parentStyle,
                    parentElement: element
                ), in: parentStyle)
                if style.isHidden { continue }
                let childLink: String?
                if child.tagName().lowercased() == "a",
                   let href = semanticElement.attribute("href"),
                   !href.isEmpty {
                    childLink = href
                } else {
                    childLink = inheritedLink
                }
                let childNode = ComputedStyleNode(
                    tag: child.tagName().lowercased(),
                    semanticElement: semanticElement,
                    style: style,
                    children: children(of: child, path: semanticElement.semanticPath, parentStyle: style,
                                       parentElement: child, inheritedLink: childLink),
                    nodeID: nextNodeID,
                    linkTarget: childLink,
                    anchorID: linkAnchorID(of: semanticElement)
                )
                nextNodeID += 1
                if let kind = ExternalEmbeds.kind(of: child, semantic: semanticElement) {
                    recordExternalEmbed(child, kind: kind, nodeID: childNode.nodeID)
                }
                if let report = readerConfig.onDiagnostic {
                    report(CSSFrontendDiagnostic(stage:.style,stylesheet:nil,semanticPath:Self.diagnosticPath(child),property:nil,
                        message:"layoutNode=\(childNode.nodeID)"))
                }
                result.append(.element(childNode))
            }
        }
        if parentStyle.isFlexContainer {
            return FlexSupport.items(of: result, container: parentStyle, nextNodeID: &nextNodeID,
                                     linkTarget: inheritedLink)
        }
        let isRuby = element.tagName().lowercased() == "ruby"
        let tabled = Self.wrappingStrayTableContent(result, parent: parentStyle, isRuby: isRuby,
                                                    nextNodeID: &nextNodeID)
        return applyingFirstLetter(to: Self.wrappingStrayTableCells(tabled, parent: parentStyle, isRuby: isRuby),
                                   element: element, style: parentStyle)
    }

    /// Out of line: the walk above recurses once per element, and Xcode 16.4's
    /// unoptimised build gives each frame the locals of every branch it inlines.
    @inline(never)
    private func recordExternalEmbed(_ element: Element, kind: BrowserExternalEmbedKind, nodeID: Int) {
        do {
            externalEmbedSources[nodeID] = try ExternalEmbeds.source(of: element, kind: kind)
        } catch {
            // Not recorded, the element lays out its content as text; the host is told.
            readerConfig.onDiagnostic?(CSSFrontendDiagnostic(stage: .style, stylesheet: nil,
                semanticPath: Self.diagnosticPath(element), property: nil,
                message: "externalEmbed=\(kind.rawValue) serializeFailed=\(error)"))
        }
    }

    /// The rest of CSS 2.1 §17.2.1's anonymous table objects (`wrappingStrayTableCells` makes
    /// the row and table a stray cell takes): content a table, a row group or a row holds that
    /// is not a part of it — text, an inline or a block, as a `display: table` div may hold —
    /// gets the anonymous cell, and the row around it, that a browser puts there; rows, row
    /// groups, captions and columns outside a table get one anonymous table. White space at
    /// either end of such a run stays outside it, where the box tree passes it by. A run of
    /// cells alone is left to `wrappingStrayTableCells`. A picture is never a table part
    /// (`TableSupport.isPicture`): given a table role, it is content like any other; nor is a
    /// ruby's `rt` or `rp` (`isRuby`), which the box tree reads as the ruby's reading.
    @inline(never)
    static func wrappingStrayTableContent(_ children: [StyleTreeChild], parent: ComputedStyle,
                                          isRuby: Bool = false, nextNodeID: inout Int) -> [StyleTreeChild] {
        // A column group's columns are its own; nothing in it is rendered.
        guard parent.display != .tableColumnGroup, parent.display != .tableColumn else { return children }
        let parts: Set<CSSDisplay> = [.tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow,
                                      .tableCaption, .tableColumn, .tableColumnGroup]
        let groups: Set<CSSDisplay> = [.tableRowGroup, .tableHeaderGroup, .tableFooterGroup]
        func display(_ child: StyleTreeChild) -> CSSDisplay? {
            guard case .element(let node) = child else { return nil }
            return TableSupport.isPicture(node) || isRuby && isReading(node) ? .inline : node.style.display
        }
        func isBlank(_ child: StyleTreeChild) -> Bool {
            if case .text(let text) = child { return isCollapsibleBlank(text, in: parent) }
            return false
        }
        // An inline-table of plain content is one box on the line (`TableSupport.laysOutAsInlineTable`).
        let inTable = parent.display == .table || (parent.isInlineTable && children.contains {
            display($0).map { parts.contains($0) || $0 == .tableCell } == true })
        let inGroup = groups.contains(parent.display)
        let inRow = parent.display == .tableRow
        // Whether `child` belongs to the run being wrapped, and whether a run is wrapped at all.
        let belongs: (StyleTreeChild) -> Bool
        let wraps: ([StyleTreeChild]) -> Bool
        if inRow {
            belongs = { display($0).map { $0 != .tableCell && $0 != CSSDisplay.none } ?? true }
            wraps = { $0.contains { !isBlank($0) } }
        } else if inTable || inGroup {
            let own: Set<CSSDisplay> = inTable ? parts : [.tableRow]
            belongs = { display($0).map { !own.contains($0) && $0 != CSSDisplay.none } ?? true }
            wraps = { $0.contains { !isBlank($0) && display($0) != .tableCell } }
        } else {
            belongs = { display($0).map { parts.contains($0) || $0 == .tableCell } ?? false }
            wraps = { $0.contains { display($0).map(parts.contains) == true } }
        }
        guard children.contains(where: { belongs($0) && !isBlank($0) }) else { return children }
        func anonymous(_ display: CSSDisplay, _ kids: [StyleTreeChild], nextNodeID: inout Int) -> StyleTreeChild {
            var style = BoxTreeBuilder.anonymousBlockStyle(inheriting: parent)
            style.display = display
            if display == .table {
                style.borderCollapse = .separate
                style.borderSpacingHorizontal = .px(0)
                style.borderSpacingVertical = .px(0)
            }
            // Where the run's first element stands; a run that opens with text takes a new identity.
            let id: Int
            if case .element(let first)? = kids.first(where: { if case .element = $0 { return true }; return false }) {
                id = first.nodeID
            } else {
                id = nextNodeID
                nextNodeID += 1
            }
            // What the new box holds is wrapped as its own role asks: a row's stray content in
            // cells, a table's stray cells in rows, table parts in a new cell's flow in a table.
            let inner = wrappingStrayTableCells(
                wrappingStrayTableContent(kids, parent: style, nextNodeID: &nextNodeID), parent: style)
            return .element(ComputedStyleNode(tag: "", semanticElement: nil, style: style, children: inner,
                                              nodeID: id, linkTarget: nil, anchorID: nil))
        }
        var result: [StyleTreeChild] = []
        var run: [StyleTreeChild] = []
        var trailingBlank: [StyleTreeChild] = []
        func flush(nextNodeID: inout Int) {
            if wraps(run) {
                result.append(anonymous(inRow ? .tableCell : (inTable || inGroup) ? .tableRow : .table, run,
                                        nextNodeID: &nextNodeID))
            } else {
                result += run
            }
            result += trailingBlank
            run = []
            trailingBlank = []
        }
        for child in children {
            if belongs(child) && !isBlank(child) {
                run += trailingBlank
                trailingBlank = []
                run.append(child)
            } else if isBlank(child), !run.isEmpty {
                trailingBlank.append(child)
            } else {
                flush(nextNodeID: &nextNodeID)
                result.append(child)
            }
        }
        flush(nextNodeID: &nextNodeID)
        return result
    }

    /// Whether `text` is white space that collapses away (CSS Text §4.1: only space, tab, line
    /// feed, carriage return and form feed, and not where `white-space` keeps them): a no-break
    /// or ideographic space is content, and so is white space a `pre` keeps or a line feed a
    /// `pre-line` keeps.
    static func isCollapsibleBlank(_ text: String, in style: ComputedStyle) -> Bool {
        let collapsible: String
        switch style.whiteSpace {
        case .pre, .preWrap: return false
        case .preLine: collapsible = " \t\r\u{0C}"
        case .normal, .nowrap: collapsible = " \t\n\r\u{0C}"
        }
        return text.unicodeScalars.allSatisfy { collapsible.unicodeScalars.contains($0) }
    }

    /// A ruby's `rt` or `rp`: the box tree reads it as the ruby's reading, whatever its `display`.
    private static func isReading(_ node: ComputedStyleNode) -> Bool { node.tag == "rt" || node.tag == "rp" }

    /// A `display: table-cell` box whose parent is not a row gets the row and
    /// the table CSS 2.1 §17.2.1 puts around it: cells next to each other
    /// share one anonymous row of one anonymous table. The table is as wide as
    /// its content, which is what books use a lone cell for (a picture in a
    /// box that hugs it). The anonymous boxes carry only what they inherit.
    static func wrappingStrayTableCells(_ children: [StyleTreeChild], parent: ComputedStyle,
                                        isRuby: Bool = false) -> [StyleTreeChild] {
        func isCell(_ node: ComputedStyleNode) -> Bool {
            node.style.display == .tableCell && !TableSupport.isPicture(node) && !(isRuby && isReading(node))
        }
        guard parent.display != .tableRow, children.contains(where: {
            if case .element(let node) = $0 { return isCell(node) }
            return false
        }) else { return children }
        var result: [StyleTreeChild] = []
        var cells: [StyleTreeChild] = []
        // White space between two cells belongs to neither: it is dropped,
        // unless no cell follows it.
        var pendingSpace: [StyleTreeChild] = []
        func flush() {
            guard case .element(let first)? = cells.first else { return }
            var rowStyle = BoxTreeBuilder.anonymousBlockStyle(inheriting: parent)
            rowStyle.display = .tableRow
            let row = ComputedStyleNode(tag: "", semanticElement: nil, style: rowStyle, children: cells,
                                        nodeID: first.nodeID, linkTarget: nil, anchorID: nil)
            // Straight inside a table or a row group, only the row is missing. A
            // cell's content is flow again: cells in it get a table of their own.
            if parent.display == .table || parent.isInlineTable || parent.display == .tableRowGroup
                || parent.display == .tableHeaderGroup || parent.display == .tableFooterGroup {
                result.append(.element(row))
                cells = []
                return
            }
            var tableStyle = BoxTreeBuilder.anonymousBlockStyle(inheriting: parent)
            tableStyle.display = .table
            tableStyle.borderCollapse = .separate
            tableStyle.borderSpacingHorizontal = .px(0)
            tableStyle.borderSpacingVertical = .px(0)
            // The anonymous boxes stand where the first cell stands; they are
            // no element, so they have no anchor, link or semantics.
            result.append(.element(ComputedStyleNode(tag: "", semanticElement: nil, style: tableStyle,
                                                     children: [.element(row)], nodeID: first.nodeID,
                                                     linkTarget: nil, anchorID: nil)))
            cells = []
        }
        for child in children {
            switch child {
            case .element(let node) where isCell(node):
                pendingSpace = []
                cells.append(child)
            case .text(let text) where !cells.isEmpty && isCollapsibleBlank(text, in: parent):
                pendingSpace.append(child)
            default:
                flush()
                result += pendingSpace
                pendingSpace = []
                result.append(child)
            }
        }
        flush()
        result += pendingSpace
        return result
    }

    /// Materialize the pseudo-element before box construction. The source
    /// characters remain ordinary text; the existing float/inline pipeline
    /// owns layout, drawing and geometry for the initial just like other boxes.
    private func applyingFirstLetter(to children: [StyleTreeChild], element: Element, style: ComputedStyle) -> [StyleTreeChild] {
        guard style.display == .block else { return children }
        let matched = firstLetterRules.filter { !$0.isDarkMedia && $0.selector.matches(element: element, parent: element.parent()) }
            .sorted { $0.specificity == $1.specificity ? $0.order < $1.order : $0.specificity < $1.specificity }
        guard !matched.isEmpty else { return children }
        /// Appends the text before the first atomic box; false once one is met, at any depth.
        func text(_ children: [StyleTreeChild], into result: inout String) -> Bool {
            for child in children {
                switch child {
                case .text(let value): result += value
                case .element(let node):
                    // An inline-block is atomic: its text is not on this line. So are a
                    // formula and a vector svg, which lay out on their own (WebKit's
                    // `display: math`) or become the host's picture.
                    if [.block, .inlineBlock].contains(node.style.display) || node.style.isFloated
                        || ["img", "br", "ruby"].contains(node.tag)
                        || externalEmbedSources[node.nodeID] != nil { return false }
                    if !text(node.children, into: &result) { return false }
                }
            }
            return true
        }
        var content = ""
        _ = text(children, into: &content)
        var count = 0
        var hasLetter = false
        for character in content {
            let punctuation = character.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
            if !hasLetter && character.isWhitespace { count += String(character).utf16.count; continue }
            if hasLetter && !punctuation { break }
            count += String(character).utf16.count
            if !punctuation { hasLetter = true }
        }
        guard hasLetter else { return children }
        func styled(_ original: ComputedStyle) -> ComputedStyle {
            var value = original.inherited(from: original)
            let ctx = ApplyContext(parent: original, rootFontSize: rootFontSize, textColor: textColor, backgroundColor: backgroundColor, configFontFamilies: configFontFamilies, writingMode: readerConfig.writingMode)
            for rule in matched { cascadeApply(rule.declarations, order: rule.declarationOrder, to: &value, ctx: ctx) }
            for rule in matched { cascadeApply(rule.importantDeclarations, order: rule.declarationOrder, to: &value, ctx: ctx) }
            value.finalizeLineHeight(rootFontSize: rootFontSize)
            value.finalizeLetterSpacing(rootFontSize: rootFontSize)
            // The letter sits on its block's lines, whatever box it is cut from.
            value.paragraphIsRightToLeft = original.paragraphIsRightToLeft
            return value
        }
        func split(_ children: [StyleTreeChild], remaining: inout Int) -> ([StyleTreeChild], [StyleTreeChild]) {
            var prefix: [StyleTreeChild] = []; var suffix: [StyleTreeChild] = []
            for child in children {
                guard remaining > 0 else { suffix.append(child); continue }
                switch child {
                case .text(let value):
                    let ns = value as NSString; let length = min(remaining, ns.length)
                    prefix.append(.text(ns.substring(to: length)))
                    if length < ns.length { suffix.append(.text(ns.substring(from: length))) }
                    remaining -= length
                case .element(let node):
                    let (a, b) = split(node.children, remaining: &remaining)
                    var inlineStyle = styled(node.style)
                    inlineStyle.cssFloat = .none; inlineStyle.display = .inline
                    inlineStyle.marginTop = .px(0); inlineStyle.marginBottom = .px(0)
                    inlineStyle.marginLeft = .px(0); inlineStyle.marginRight = .px(0)
                    if !a.isEmpty {
                        prefix.append(.element(ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: inlineStyle, children: a, nodeID: node.nodeID, linkTarget: node.linkTarget, anchorID: node.anchorID)))
                    }
                    if !b.isEmpty {
                        suffix.append(.element(ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: node.style, children: b, nodeID: nextNodeID, linkTarget: node.linkTarget, anchorID: a.isEmpty ? node.anchorID : nil)))
                        nextNodeID += 1
                    }
                }
            }
            return (prefix, suffix)
        }
        let (prefix, suffix) = split(children, remaining: &count)
        var initialStyle = styled(style)
        initialStyle.textIndent = .initial
        initialStyle.display = initialStyle.isFloated ? .block : .inline
        let initial = ComputedStyleNode(tag: "::first-letter", semanticElement: nil, style: initialStyle, children: prefix, nodeID: nextNodeID, linkTarget: nil, anchorID: nil)
        nextNodeID += 1
        return [.element(initial)] + suffix
    }

    private func linkAnchorID(of element: HTMLDOMElementSnapshot) -> String? {
        let value = element.attribute("id") ?? ""
        return value.isEmpty ? nil : value
    }

    // MARK: - Link anchors (Phase 3A)

    /// nodeID → the `<a href>` that owns it, for the anchor AND every node
    /// inside it.
    ///
    /// A separate walk over the FINISHED tree rather than bookkeeping during the
    /// build, because `nextNodeID` is consumed by the recursion into a node's
    /// children before the node itself is numbered: while an `<a>`'s subtree is
    /// being built its own nodeID does not exist yet. Renumbering to pre-order
    /// would change `nodeCount` (the root's id doubles as the node total) and
    /// every fragment's nodeID with it; one extra walk costs nothing by
    /// comparison.
    ///
    /// Only nodes under a link are recorded, so this map stays tiny for ordinary
    /// prose.
    static func collectLinkAnchors(_ root: ComputedStyleNode) -> [Int: LinkAnchorInfo] {
        var map: [Int: LinkAnchorInfo] = [:]
        walkLinkAnchors(root, inherited: nil, into: &map)
        return map
    }

    private static func walkLinkAnchors(
        _ node: ComputedStyleNode,
        inherited: LinkAnchorInfo?,
        into map: inout [Int: LinkAnchorInfo]
    ) {
        var current = inherited
        if let element = node.semanticElement, node.tag == "a",
           let href = element.attribute("href"), !href.isEmpty {
            current = LinkAnchorInfo(
                anchorNodeID: node.nodeID,
                semantic: element.linkSemantic
            )
        }
        if let current {
            map[node.nodeID] = current
        }
        for child in node.children {
            guard case .element(let childNode) = child else { continue }
            walkLinkAnchors(childNode, inherited: current, into: &map)
        }
    }

    // MARK: - Cascade for one element

    // The two table helpers below stay out of `resolvedStyle`: an unoptimized
    // build gives each read of the parent style a copy of the whole style in
    // the frame of the function that reads it, and `resolvedStyle` is on the
    // deepest path of a nested chapter's stack (`NestingStackTests`).

    /// html.css: `tr, td, th { vertical-align: inherit }`, and `table > tr
    /// { vertical-align: middle }` for a row written straight in a table, as
    /// XHTML leaves it: a cell takes its row's alignment, a row its group's.
    @inline(never)
    private static func inheritTableAlignment(tag: String, parent: ComputedStyle, parentElement: Element?,
                                              to style: inout ComputedStyle) {
        let inTable = tag == "tr" && parentElement?.tagName().lowercased() == "table"
        style.verticalAlign = inTable ? .middle : parent.verticalAlign
    }

    /// The element's `direction` as its cascade leaves it, decided before any declaration
    /// applies: a logical side (`padding-inline-start`, the UA's list indent) maps by the
    /// element's computed direction, wherever `direction` is declared. In cascade order:
    /// the inherited direction; the HTML `dir` attribute, as the HTML rendering section's
    /// `[dir=rtl i] { direction: rtl }` has it (`auto` keeps the inherited direction:
    /// picking one from the text is not supported; read here rather than through the
    /// public hint types, as `valign` is); author rules, the inline style, then their
    /// `!important` declarations, later winning. Horizontal writing only: a vertical
    /// chapter's lines and blocks run by its writing mode.
    @inline(never)
    fileprivate static func cascadedDirection(
        parent: ComputedStyle, semanticElement: HTMLDOMElementSnapshot, matched: [CSSRule],
        inline: CSSParser.DeclarationBlock, writingMode: ReaderWritingMode
    ) -> Bool {
        guard writingMode == .horizontal else { return false }
        var rightToLeft = parent.isRightToLeft
        switch semanticElement.htmlSemanticElement.attribute(named: "dir")?.lowercased() {
        case "rtl": rightToLeft = true
        case "ltr": rightToLeft = false
        default: break
        }
        func take(_ declarations: [String: String]) {
            guard let value = declarations["direction"]?.trimmingCharacters(in: .whitespaces).lowercased() else { return }
            switch value {
            case "rtl": rightToLeft = true
            case "ltr", "initial": rightToLeft = false
            case "inherit", "unset": rightToLeft = parent.isRightToLeft
            default: break
            }
        }
        for rule in matched { take(rule.declarations) }
        take(inline.normal)
        for rule in matched { take(rule.importantDeclarations) }
        take(inline.important)
        return rightToLeft
    }

    /// The direction of the block an element's inline content sits in: an inline box's is
    /// its parent's, anything else's its own.
    @inline(never)
    fileprivate static func resolveParagraphDirection(_ style: inout ComputedStyle, parent: ComputedStyle) {
        style.paragraphIsRightToLeft = style.display == .inline ? parent.paragraphIsRightToLeft : style.isRightToLeft
    }

    /// `end` alignments turned into a side by the element's own direction, its cascade done.
    @inline(never)
    fileprivate static func resolveEndAlignments(_ style: inout ComputedStyle) {
        if style.textAlignIsEnd { style.textAlign = style.isRightToLeft ? .left : .right }
        if style.textAlignLastIsEnd { style.textAlignLast = style.isRightToLeft ? .left : .right }
    }

    /// `valign` on a table part is a hint for `vertical-align` (HTML §15.3.8;
    /// WebKit `HTMLTablePartElement`). Read here rather than through the public
    /// hint types, which the app's own paginator switches over exhaustively.
    @inline(never)
    fileprivate static func applyValign(of semanticElement: HTMLDOMElementSnapshot, to style: inout ComputedStyle,
                                        ctx: ApplyContext) {
        guard let raw = semanticElement.htmlSemanticElement.attribute(named: "valign")?.lowercased(),
              ["top", "middle", "bottom", "baseline"].contains(raw) else { return }
        ComputedStylePropertyApplier.apply(key: "vertical-align", value: raw, to: &style, ctx: ctx)
    }

    /// The user origin (CSS Cascade 4 §6.1): the host's rules that match `element`, by
    /// specificity then order, after the UA's declarations and before every author's. Kept
    /// out of `resolvedStyle`'s frame, which recursion makes the deepest.
    @inline(never)
    private func applyUserRules(to style: inout ComputedStyle, element: Element, parentElement: Element?,
                                ctx: ApplyContext) {
        let matched = userRules.filter { $0.selector.matches(element: element, parent: parentElement) }
            .sorted { $0.specificity == $1.specificity ? $0.order < $1.order : $0.specificity < $1.specificity }
        for rule in matched {
            cascadeApply(rule.declarations, order: rule.declarationOrder, to: &style, ctx: ctx)
        }
    }

    /// mathml.css: `math[display="block" i] { display: block }`, a default the author's CSS
    /// overrides. A prefixed `<m:math>` is the same element.
    @inline(never)
    private static func applyMathDisplay(of element: Element, to style: inout ComputedStyle) {
        guard ExternalEmbeds.isMath(element),
              element.getAttributes()?.get(key: "display").trimmingCharacters(in: .whitespaces)
                .lowercased() == "block" else { return }
        style.display = .block
    }

    private func resolvedStyle(
        for element: Element,
        semanticElement: HTMLDOMElementSnapshot,
        parent: ComputedStyle,
        parentElement: Element?
    ) -> ComputedStyle {
        var style = parent.inherited(from: parent)
        let tag = element.tagName().lowercased()
        let ua = UserAgentStyle.basis(for: tag)
        style = style.applyingUA(ua)
        if tag == "tr" || tag == "td" || tag == "th" {
            Self.inheritTableAlignment(tag: tag, parent: parent, parentElement: parentElement, to: &style)
        }
        if tag == "rt" {
            style.fontSize = parent.fontSize * 0.5
        }
        // html.css: `dialog { display: none }`, `dialog[open] { display: block }`.
        // Hidden after the cascade only if no author rule shows it.
        let closedDialog = tag == "dialog" && element.hasAttr("open") == false
        if tag == "dialog" { style.display = closedDialog ? .none : .block }
        Self.applyMathDisplay(of: element, to: &style)
        let ctx = ApplyContext(parent: parent, rootFontSize: rootFontSize, textColor: textColor, backgroundColor: backgroundColor, configFontFamilies: configFontFamilies, writingMode: readerConfig.writingMode)
        var nestedInList = false
        if UserAgentStyle.nestedListMarginAncestors.contains(tag) {
            var listAncestors = 0
            var cursor = element.parent()
            while let ancestor = cursor {
                let name = ancestor.tagName().lowercased()
                if UserAgentStyle.listContainerTags.contains(name) { listAncestors += 1 }
                if UserAgentStyle.nestedListMarginAncestors.contains(name) { nestedInList = true }
                cursor = ancestor.parent()
            }
            if let type = UserAgentStyle.listStyleType(for: tag, listAncestors: listAncestors) {
                style.listStyleType = type
            }
        }
        let matchedIndices = rules.indices.filter { rules[$0].selector.matches(element: element, parent: parentElement) }
        matchedRuleIndices.formUnion(matchedIndices)
        styledElements.insert(ObjectIdentifier(element))
        let matched = matchedIndices.map { rules[$0] }
            .sorted { lhs, rhs in
                if lhs.specificity == rhs.specificity { return lhs.order < rhs.order }
                return lhs.specificity < rhs.specificity
            }
        let inlineDecl = CSSParser.parseDeclarationBlock((try? element.attr("style")) ?? "")
        // The element's direction first: the UA's logical sides (`padding-inline-start` on a
        // list) and the author's take their physical side from it.
        style.isRightToLeft = Self.cascadedDirection(
            parent: parent, semanticElement: semanticElement, matched: matched, inline: inlineDecl,
            writingMode: readerConfig.writingMode)
        for (property, value) in UserAgentStyle.declarations(for: tag, nestedInList: nestedInList) {
            ComputedStylePropertyApplier.apply(key: property, value: value, to: &style, ctx: ctx)
        }
        if !userRules.isEmpty {
            applyUserRules(to: &style, element: element, parentElement: parentElement, ctx: ctx)
        }

        // HTML presentational hints form their own cascade origin between UA
        // defaults and author CSS. Keep normalization outside the CSS frontend
        // so a future Lexbor DOM adapter can feed the same typed declarations.
        Self.applyPresentationalHints(
            HTMLPresentationalHintExtractor.extract(
                from: semanticElement.htmlSemanticElement
            ),
            to: &style,
            rootFontSize: rootFontSize
        )
        if ["thead", "tbody", "tfoot", "tr", "td", "th"].contains(tag) {
            Self.applyValign(of: semanticElement, to: &style, ctx: ctx)
        }

        for rule in matched {
            cascadeApply(rule.declarations, order: rule.declarationOrder, to: &style, ctx: ctx)
        }

        cascadeApply(inlineDecl.normal, order: inlineDecl.order, to: &style, ctx: ctx)

        for rule in matched {
            cascadeApply(rule.importantDeclarations, order: rule.declarationOrder, to: &style, ctx: ctx)
        }
        cascadeApply(inlineDecl.important, order: inlineDecl.order, to: &style, ctx: ctx)

        Self.resolveEndAlignments(&style)
        if let language = semanticElement.attribute("lang") ?? semanticElement.attribute("xml:lang") {
            style.language = language.isEmpty ? nil : language
        }
        if tag == "q" { style.quoteDepth = parent.quoteDepth + 1 }
        if semanticElement.attribute("hidden") != nil { style.isHidden = true }
        // html.css: `audio:not([controls]) { display: none !important }`. A book's
        // soundtrack, or a reading app's own audio hook, shows nothing.
        if tag == "audio", semanticElement.attribute("controls") == nil {
            style.display = .none
            style.isHidden = true
        }
        if closedDialog, style.display == .none { style.isHidden = true }
        style.finalizeLineHeight(rootFontSize: rootFontSize)
        style.finalizeLetterSpacing(rootFontSize: rootFontSize)
        style.finalizeTextIndent(rootFontSize: rootFontSize, countsLetterSpacing: readerConfig.letterSpacesTextIndent)
        style.finalizeBorderLengths(rootFontSize: rootFontSize)
        // An absolutely positioned box is a block container whatever it was
        // (CSS 2.1 §9.7): `inline-flex` on a positioned label lays out as `flex`.
        if style.isAbsolutelyPositioned, style.display == .inline || style.display == .inlineBlock {
            style.display = .block
        }
        // vertical-align shifts inline-level boxes only (CSS 2.1 §10.8.1): a
        // block container or table cell never raises its own text, and a cell
        // reads the keyword as its alignment instead.
        if style.display != .inline, style.display != .inlineBlock {
            style.verticalAlignOffset = 0
        }
        Self.resolveParagraphDirection(&style, parent: parent)
        style.textDecorationsInEffect = style.decorationsInEffect(inheriting: parent.textDecorationsInEffect)
        if let report = readerConfig.onDiagnostic {
            let path = Self.diagnosticPath(element)
            for rule in matched {
                report(CSSFrontendDiagnostic(stage:.selector,stylesheet:rule.sourceStylesheet,semanticPath:path,property:nil,
                    message:"matched selector=\(rule.sourceSelector) order=\(rule.order) specificity=\(rule.specificity) normal=\(rule.declarations.sorted { $0.key < $1.key }) important=\(rule.importantDeclarations.sorted { $0.key < $1.key })"))
            }
            let declarations = matched.map { "order=\($0.order) specificity=\($0.specificity) normal=\($0.declarations.sorted { $0.key < $1.key }) important=\($0.importantDeclarations.sorted { $0.key < $1.key })" }.joined(separator:"; ")
            report(CSSFrontendDiagnostic(stage:.style,stylesheet:nil,semanticPath:path,property:nil,
                message:"\(declarations); inline=\(inlineDecl.merged.sorted { $0.key < $1.key }); computed font=\(style.fontFamilies) size=\(style.fontSize) lineHeight=\(String(describing:style.lineHeight)) indent=\(style.textIndent) align=\(style.textAlign.rawValue) hyphens=\(style.hyphens) lang=\(style.language ?? "unknown")"))
        }
        return style
    }

    private static func diagnosticPath(_ element: Element) -> String {
        var components: [String] = []
        var cursor: Element? = element
        while let current = cursor {
            let siblings = current.parent()?.getChildNodes().compactMap { $0 as? Element } ?? []
            let index = (siblings.firstIndex { $0 == current } ?? 0) + 1
            components.insert("\(current.tagName())[\(index)]", at:0)
            cursor = current.parent()
        }
        return components.joined(separator:"/")
    }

    static func applyPresentationalHints(
        _ hints: [HTMLPresentationalHint],
        to style: inout ComputedStyle,
        rootFontSize: CGFloat
    ) {
        func length(_ dimension: HTMLPresentationalDimension) -> CSSLength {
            switch dimension {
            case .pixels(let value): return .px(value)
            case .percentage(let fraction): return .percent(fraction)
            }
        }
        func uiColor(_ color: CSSRGB) -> PlatformColor {
            PlatformColor(red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
                    blue: CGFloat(color.blue) / 255, alpha: 1)
        }
        for hint in hints {
            switch (hint.property, hint.value) {
            case (.width, .dimension(let dimension)):
                style.width = length(dimension)
            case (.height, .dimension(let dimension)):
                style.height = length(dimension)
                style.heightIsPresentational = true
            case (.listStyleType, .listStyleType(let type)):
                style.listStyleType = type == .none ? .none : .counterStyle(type.rawValue)
            case (.color, .color(let color)):
                style.color = uiColor(color)
            case (.backgroundColor, .color(let color)):
                style.backgroundColor = uiColor(color)
            case (.borderColor, .color(let color)):
                let c = uiColor(color)
                style.borderTopColor = c; style.borderRightColor = c
                style.borderBottomColor = c; style.borderLeftColor = c
            case (.borderStyle, .solidBorderStyle):
                style.borderTopStyle = .solid; style.borderRightStyle = .solid
                style.borderBottomStyle = .solid; style.borderLeftStyle = .solid
            case (.borderStyle, .noBorderStyle):
                style.borderTopStyle = .none; style.borderRightStyle = .none
                style.borderBottomStyle = .none; style.borderLeftStyle = .none
            case (.borderBottomWidth, .dimension(let dimension)):
                style.pendingBorderBottomWidth = length(dimension)
            case (.marginLeft, .dimension(let dimension)):
                style.marginLeft = length(dimension)
            case (.marginLeft, .auto):
                style.marginLeft = .auto
            case (.marginRight, .dimension(let dimension)):
                style.marginRight = length(dimension)
            case (.marginRight, .auto):
                style.marginRight = .auto
            case (.fontSize, .fontSize(let keyword)):
                // An absolute keyword; the parent size is never read.
                if let size = ComputedStylePropertyApplier.resolveFontSize(
                    keyword.rawValue, parentSize: style.fontSize, root: rootFontSize) {
                    style.fontSize = size
                }
            case (.fontFamily, .fontFamily(let list)):
                style.fontFamilies = ComputedStylePropertyApplier.fontFamilyList(list.lowercased())
            default:
                // The extractor pairs every property with its own kind of value.
                continue
            }
        }
    }
}

fileprivate struct ApplyContext {
    let parent: ComputedStyle
    let rootFontSize: CGFloat
    let textColor: PlatformColor
    let backgroundColor: PlatformColor
    let configFontFamilies: [String]
    /// Logical properties map to physical sides for this writing mode.
    let writingMode: ReaderWritingMode
}

extension ComputedStyle {
    /// Applies UA defaults onto an inherited style: UA sets non-inherited box
    /// props. Font sizes are relative and go through the cascade
    /// (`UserAgentStyle.declarations`), except `rt`'s half size, which
    /// `resolvedStyle` sets itself.
    mutating func applyingUA(_ ua: ComputedStyle) -> ComputedStyle {
        display = ua.display
        isListItem = ua.isListItem
        isHidden = ua.isHidden
        width = ua.width
        height = ua.height
        marginTop = ua.marginTop
        marginRight = ua.marginRight
        marginBottom = ua.marginBottom
        marginLeft = ua.marginLeft
        paddingTop = ua.paddingTop
        paddingRight = ua.paddingRight
        paddingBottom = ua.paddingBottom
        paddingLeft = ua.paddingLeft
        // Non-inherited table roles: the UA gives rows middle alignment and
        // tables the separated-borders defaults.
        verticalAlign = ua.verticalAlign
        borderCollapse = ua.borderCollapse
        borderSpacingHorizontal = ua.borderSpacingHorizontal
        borderSpacingVertical = ua.borderSpacingVertical
        // `white-space` is inherited; a UA default (only `<pre>`) overrides it.
        if ua.whiteSpace != .normal { whiteSpace = ua.whiteSpace }
        if ua.fontWeight != 400 { fontWeight = ua.fontWeight }
        if ua.isItalic { isItalic = true }
        return self
    }
}

extension ComputedStylePropertyApplier {
    /// Applies a client's declarations (`BrowserParagraphPiece`) to `style`, which inherits
    /// from `parent`, as the cascade applies an element's: font size first, then the rest in
    /// order, `!important` after, and the cascade's own finishing of lengths.
    @inline(never)
    static func applyClientDeclarations(_ css: String, to style: inout ComputedStyle, parent: ComputedStyle,
                                        config: BrowserLayoutConfig) {
        let block = CSSParser.parseDeclarationBlock(css)
        guard !block.normal.isEmpty || !block.important.isEmpty else { return }
        let ctx = ApplyContext(parent: parent, rootFontSize: config.rootFontSize, textColor: config.textColor,
                               backgroundColor: config.backgroundColor, configFontFamilies: config.fontFamilies,
                               writingMode: config.writingMode)
        for declarations in [block.normal, block.important] {
            if let fontSize = declarations["font-size"] {
                apply(key: "font-size", value: fontSize, to: &style, ctx: ctx)
            }
            for key in block.order where key != "font-size" {
                guard let value = declarations[key] else { continue }
                apply(key: key, value: value, to: &style, ctx: ctx)
            }
        }
        // `end` by the paragraph's direction, as the cascade turns it.
        ComputedStyleTreeBuilder.resolveEndAlignments(&style)
        style.finalizeLineHeight(rootFontSize: config.rootFontSize)
        style.finalizeLetterSpacing(rootFontSize: config.rootFontSize)
        style.finalizeTextIndent(rootFontSize: config.rootFontSize, countsLetterSpacing: config.letterSpacesTextIndent)
        style.finalizeBorderLengths(rootFontSize: config.rootFontSize)
    }
}

private extension ComputedStyleTreeBuilder {
    /// Applies a declaration block. `order` carries the SOURCE order of the
    /// property names; iterating `declarations` directly would apply them in
    /// Swift's per-process randomized dictionary order, which made the cascade
    /// non-deterministic across runs.
    func cascadeApply(
        _ declarations: [String: String],
        order: [String],
        to style: inout ComputedStyle,
        ctx: ApplyContext
    ) {
        // `line-height` percentages resolve against the element's COMPUTED
        // font-size, and `font-size` in the same block is always computed
        // first per CSS. Dictionary iteration order is not guaranteed, so
        // apply font-size explicitly before everything else — otherwise
        // line-height flips between runs (27.1pt vs 33.3pt on 145%).
        if let fontSize = declarations["font-size"] {
            ComputedStylePropertyApplier.apply(key: "font-size", value: fontSize, to: &style, ctx: ctx)
        }
        for key in order where key != "font-size" {
            guard let value = declarations[key] else { continue }
            ComputedStylePropertyApplier.apply(key: key, value: value, to: &style, ctx: ctx)
        }
    }
}

enum ComputedStylePropertyApplier {
    /// `caption-side`, kept out of `apply`: an unoptimized build gives each
    /// read of `ctx.parent` a copy of the whole style in the frame of the
    /// function that reads it, and `apply` is on the deepest path of a nested
    /// chapter's stack (`NestingStackTests`). A property that reads the parent
    /// is added the same way.
    @inline(never)
    fileprivate static func applyCaptionSide(_ value: String, to style: inout ComputedStyle, ctx: ApplyContext) {
        switch value {
        case "bottom": style.captionSideBottom = true
        case "top": style.captionSideBottom = false
        case "inherit", "unset": style.captionSideBottom = ctx.parent.captionSideBottom
        case "initial": style.captionSideBottom = false
        default: break
        }
    }

    /// `break-before`, `break-after` and their CSS 2.1 spellings `page-break-before` and
    /// `page-break-after`, kept out of `apply` as `applyCaptionSide` is: a value that forces a
    /// page break sets `side`, one that does not (`auto`, `avoid`, a column or region break)
    /// clears it. A value it does not know is dropped, and the one before it stands.
    @inline(never)
    fileprivate static func applyPageBreak(
        _ value: String, _ side: WritableKeyPath<ComputedStyle, Bool>, to style: inout ComputedStyle, ctx: ApplyContext
    ) {
        switch value {
        case "page", "always", "left", "right", "recto", "verso": style[keyPath: side] = true
        case "auto", "avoid", "avoid-page", "avoid-column", "column", "avoid-region", "region", "initial", "unset":
            style[keyPath: side] = false
        case "inherit": style[keyPath: side] = ctx.parent[keyPath: side]
        default: break
        }
    }

    /// `text-orientation`, kept out of `apply` as `applyCaptionSide` is. A value it does
    /// not know is dropped, and the one before it stands.
    @inline(never)
    fileprivate static func applyTextOrientation(_ value: String, prefixed: Bool, to style: inout ComputedStyle,
                                                 ctx: ApplyContext) {
        switch value {
        // An inherited property: with no user-agent value to go back to, `revert` is `unset`.
        case "inherit", "unset", "revert", "revert-layer": style.textOrientation = ctx.parent.textOrientation
        case "initial": style.textOrientation = .mixed
        default:
            if let orientation = CSSTextOrientation.parse(value, prefixed: prefixed) { style.textOrientation = orientation }
        }
    }

    /// `object-fit`, kept out of `apply` as `applyCaptionSide` is. Not inherited:
    /// `inherit` takes the parent's. A vertical chapter's pictures fill their boxes:
    /// its layout turns a picture's box, not a painted area inside it.
    @inline(never)
    fileprivate static func applyObjectFit(_ value: String, to style: inout ComputedStyle, ctx: ApplyContext) {
        guard ctx.writingMode == .horizontal else {
            style.objectFit = .fill
            return
        }
        switch value {
        case "fill", "initial", "unset": style.objectFit = .fill
        case "contain": style.objectFit = .contain
        case "cover": style.objectFit = .cover
        case "none": style.objectFit = .none
        case "scale-down": style.objectFit = .scaleDown
        case "inherit": style.objectFit = ctx.parent.objectFit
        default: break
        }
    }

    /// A `height` from CSS, which takes the place of one an HTML attribute gave
    /// (`ComputedStyle.heightIsPresentational`). Out of `apply` as `applyCaptionSide` is.
    @inline(never)
    fileprivate static func markHeightAuthored(_ style: inout ComputedStyle) {
        if style.heightIsPresentational { style.heightIsPresentational = false }
    }

    fileprivate static func apply(key: String, value raw: String, to style: inout ComputedStyle, ctx: ApplyContext) {
        // CSS keywords are case-insensitive, so the folded value drives every
        // keyword comparison below. A `url()` payload is NOT a keyword — it is a
        // path, and paths are case-sensitive. Folding it produced
        // `../images/x.jpg` for an authored `../Images/x.jpg` (and
        // `reader-book://id/oebps/…` for a stylesheet URL already rewritten by
        // `EPUBStyleResolver.rewriteResourceURLs`), so the source the style tree
        // asked the image loader for could never equal the key the prefetcher
        // stored: every authored body background-image silently resolved to nil.
        // `preserved` therefore feeds anything that carries a URL.
        let preserved = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = preserved.lowercased()
        guard !value.isEmpty else { return }
        if let longhands = logicalShorthandLonghands(key: key, value: preserved) {
            for (longhand, longhandValue) in longhands {
                apply(key: longhand, value: longhandValue, to: &style, ctx: ctx)
            }
            return
        }
        if let physical = LogicalGeometry.physicalProperty(forLogical: key, mode: ctx.writingMode,
                                                            rightToLeft: style.isRightToLeft) {
            apply(key: physical, value: raw, to: &style, ctx: ctx)
            return
        }
        switch key {
        case "display":
            let display: CSSDisplay
            switch value {
            case "none": display = .none
            // A list item is a block that also generates a marker.
            case "block", "list-item": display = .block
            case "inline": display = .inline
            case "inline-block": display = .inlineBlock
            case "inline-table": display = .inlineBlock
            // A flex container is a block or an inline-block on the outside.
            case "flex": display = .block
            case "inline-flex": display = .inlineBlock
            case "table": display = .table
            case "table-row-group": display = .tableRowGroup
            case "table-header-group": display = .tableHeaderGroup
            case "table-footer-group": display = .tableFooterGroup
            case "table-row": display = .tableRow
            case "table-cell": display = .tableCell
            case "table-caption": display = .tableCaption
            case "table-column": display = .tableColumn
            case "table-column-group": display = .tableColumnGroup
            // `display` is not inherited: `unset` is its initial value, inline.
            case "initial", "unset": display = .inline
            case "inherit":
                style.display = ctx.parent.display
                if ctx.parent.display == .none { style.isHidden = true }
                style.isListItem = ctx.parent.isListItem
                return
            // An unparsed value is dropped and changes nothing, list item included.
            default: return
            }
            style.display = display
            style.isInlineTable = value == "inline-table"
            style.isFlexContainer = value == "flex" || value == "inline-flex"
            if display == .none { style.isHidden = true }
            style.isListItem = value == "list-item"
        case "position":
            switch value {
            case "static", "initial", "unset": style.position = .static
            case "relative": style.position = .relative
            case "absolute": style.position = .absolute
            case "fixed": style.position = .fixed
            case "sticky", "-webkit-sticky": style.position = .sticky
            case "inherit": style.position = ctx.parent.position
            default: break
            }
        case "top": style.insetTop = Self.inset(value, current: style.insetTop)
        case "right": style.insetRight = Self.inset(value, current: style.insetRight, takesCalc: true)
        case "bottom": style.insetBottom = Self.inset(value, current: style.insetBottom)
        case "left": style.insetLeft = Self.inset(value, current: style.insetLeft, takesCalc: true)
        case "box-sizing", "-webkit-box-sizing":
            switch value {
            case "border-box": style.boxSizingBorderBox = true
            case "content-box", "initial", "unset": style.boxSizingBorderBox = false
            case "inherit": style.boxSizingBorderBox = ctx.parent.boxSizingBorderBox
            default: break
            }
        case "z-index":
            if value == "auto" { style.zIndex = nil } else if let index = Int(value) { style.zIndex = index }
        case "justify-content":
            if let alignment = FlexAlignment.parse(value) {
                style.justifyContent = alignment
                style.flex.distribution = FlexDistribution.parse(value)
            }
        case "align-items":
            if let alignment = FlexAlignment.parse(value) { style.alignItems = alignment }
        case "align-self":
            if value == "auto" { style.flex.alignSelf = nil } else if let alignment = FlexAlignment.parse(value) {
                style.flex.alignSelf = alignment
            }
        case "place-items":
            if let first = value.split(separator: " ").first, let alignment = FlexAlignment.parse(String(first)) {
                style.alignItems = alignment
            }
        case "place-content":
            // `<align-content> <justify-content>`; one value is both.
            if let last = value.split(separator: " ").last, let alignment = FlexAlignment.parse(String(last)) {
                style.justifyContent = alignment
                style.flex.distribution = FlexDistribution.parse(String(last))
            }
        case "flex-direction":
            style.flexIsColumn = value.hasPrefix("column")
        case "flex-wrap":
            style.flex.wraps = value.hasPrefix("wrap")
        case "flex-flow":
            for part in value.split(separator: " ") {
                if part.hasPrefix("row") || part.hasPrefix("column") { style.flexIsColumn = part.hasPrefix("column") }
                if part == "nowrap" || part.hasPrefix("wrap") { style.flex.wraps = part.hasPrefix("wrap") }
            }
        case "gap":
            let parts = components(value)
            if let row = parts.first.flatMap(Self.gapLength) {
                style.flex.rowGap = row
                style.flex.columnGap = parts.count > 1 ? Self.gapLength(parts[1]) ?? row : row
            }
        case "row-gap":
            if let gap = Self.gapLength(value) { style.flex.rowGap = gap }
        case "column-gap":
            if let gap = Self.gapLength(value) { style.flex.columnGap = gap }
        case "flex-grow":
            if let number = Double(value), number >= 0 { style.flex.grow = CGFloat(number) }
        case "flex-shrink":
            if let number = Double(value), number >= 0 { style.flex.shrink = CGFloat(number) }
        case "flex-basis":
            if let basis = Self.flexBasis(value) { style.flex.basis = basis.length }
        case "flex":
            Self.applyFlexShorthand(value, to: &style)
        case "order":
            if let number = Int(value) { style.flex.order = number }
        case "list-style-type":
            switch value {
            case "inherit", "unset": style.listStyleType = ctx.parent.listStyleType
            case "initial": style.listStyleType = .initial
            default: if let type = CSSListStyleType.parse(value) { style.listStyleType = type }
            }
        case "list-style-position":
            switch value {
            case "inherit", "unset": style.listStylePosition = ctx.parent.listStylePosition
            case "initial": style.listStylePosition = .outside
            default: if let position = CSSListStylePosition.parse(value) { style.listStylePosition = position }
            }
        case "list-style":
            switch value {
            case "inherit", "unset":
                style.listStyleType = ctx.parent.listStyleType
                style.listStylePosition = ctx.parent.listStylePosition
            case "initial":
                style.listStyleType = .initial
                style.listStylePosition = .outside
            default:
                guard let parsed = CSSListStyleType.parseShorthand(value) else { break }
                style.listStyleType = parsed.type
                style.listStylePosition = parsed.position
            }
        case "color":
            // On `color` itself `currentColor` is the inherited colour.
            if value == "currentcolor" { style.color = ctx.parent.color }
            else if let c = parseColor(value) { style.color = c }
        case "background-color":
            if let c = parseColor(value) { style.backgroundColor = c }
        case "float":
            // Whitelist only, via the shared parser. An unrecognised value
            // (`center`, `inline-start`, a typo) is an invalid declaration: it
            // is DROPPED, leaving the initial `none`. Never map an unknown
            // token onto a side.
            if let parsed = CSSFloat.parse(value) { style.cssFloat = parsed }
        case "clear":
            switch value {
            case "none": style.cssClear = .none
            case "left": style.cssClear = .left
            case "right": style.cssClear = .right
            case "both": style.cssClear = .both
            default: break
            }
        case "vertical-align":
            // super/sub shift the baseline; top/middle/bottom align table
            // cells. Length values degrade to baseline instead of rejecting
            // the chapter. The shift is WebKit's (`VerticalAlignShift`), from
            // the parent's own shifted baseline (measured: a `sup` in a `sup`
            // sits 6.67 + 5.72 up).
            let parentShift = ctx.parent.verticalAlignOffset
            switch value {
            case "baseline":
                style.verticalAlign = .baseline
                style.verticalAlignOffset = parentShift
            case "super", "-epub-super":
                style.verticalAlign = .sup
                style.verticalAlignOffset = parentShift + VerticalAlignShift.superscript(parentFontSize: ctx.parent.fontSize)
            case "sub", "-epub-sub":
                style.verticalAlign = .sub
                style.verticalAlignOffset = parentShift - VerticalAlignShift.subscript(parentFontSize: ctx.parent.fontSize)
            case "top":
                style.verticalAlign = .top
                style.verticalAlignOffset = parentShift
            case "middle":
                style.verticalAlign = .middle
                style.verticalAlignOffset = parentShift
            case "bottom":
                style.verticalAlign = .bottom
                style.verticalAlignOffset = parentShift
            default: break
            }
        case "caption-side":
            applyCaptionSide(value, to: &style, ctx: ctx)
        case "break-before", "page-break-before":
            applyPageBreak(value, \.breaksPageBefore, to: &style, ctx: ctx)
        case "break-after", "page-break-after":
            applyPageBreak(value, \.breaksPageAfter, to: &style, ctx: ctx)
        case "text-orientation", "-webkit-text-orientation", "-epub-text-orientation":
            applyTextOrientation(value, prefixed: key != "text-orientation", to: &style, ctx: ctx)
        case "object-fit":
            applyObjectFit(value, to: &style, ctx: ctx)
        case "border-collapse":
            switch value {
            case "collapse": style.borderCollapse = .collapse
            case "separate": style.borderCollapse = .separate
            default: break
            }
        case "border-spacing":
            let parts = components(value).map { CSSLengthResolver.parse($0) }
            switch parts.count {
            case 1:
                if let v = parts[0] { style.borderSpacingHorizontal = v; style.borderSpacingVertical = v }
            default:
                if let h = parts.first { style.borderSpacingHorizontal = h }
                if let v = parts.dropFirst().first { style.borderSpacingVertical = v }
            }
        case "background-image":
            if let source = parseBackgroundImageSource(preserved) {
                style.backgroundImageSource = source
            } else if value == "none" {
                style.backgroundImageSource = nil
            }
        case "background-size":
            if let size = parseBackgroundSize(value) { style.backgroundLayer.size = size }
        case "background-position":
            if let position = parseBackgroundPosition(components(value)) {
                style.backgroundLayer.positionX = position.x
                style.backgroundLayer.positionY = position.y
            }
        case "background-repeat":
            if let axes = parseBackgroundRepeat(components(value)) {
                style.backgroundLayer.repeatsX = axes.x
                style.backgroundLayer.repeatsY = axes.y
            }
        case "background-attachment":
            style.backgroundLayer.attachment = value.contains("fixed") ? .fixed : .scroll
        case "font-size":
            if let px = resolveFontSize(value, parentSize: ctx.parent.fontSize, root: ctx.rootFontSize) {
                style.fontSize = px
            }
        case "font-family":
            style.fontFamilies = fontFamilyList(value)
        case "font-weight":
            style.fontWeight = cssFontWeight(value, current: style.fontWeight)
        case "font-style":
            style.isItalic = value.contains("italic") || value.contains("oblique")
        case "direction":
            // Decided before the element's declarations apply (`cascadedDirection`).
            break
        case "text-align":
            if ["left", "right", "center", "justify", "start", "end"].contains(value) {
                style.textAlign = cssAlignment(value)
                style.textAlignIsEnd = value == "end"
                style.blockAlignment = nil
            } else if value == "-webkit-center" || value == "-webkit-left" || value == "-webkit-right" {
                // WebKit's legacy alignments (html.css `center`, `<div
                // align>`) align the text and also every block child that has
                // no auto inline margin (`RenderBox::computeInlineDirectionMargins`).
                let side = String(value.dropFirst("-webkit-".count))
                style.textAlign = cssAlignment(side)
                style.textAlignIsEnd = false
                style.blockAlignment = cssAlignment(side)
            } else if value == "inherit" || value == "unset" {
                style.textAlign = ctx.parent.textAlign
                style.textAlignIsEnd = ctx.parent.textAlignIsEnd
                style.blockAlignment = ctx.parent.blockAlignment
            } else if value == "initial" {
                style.textAlign = .natural
                style.textAlignIsEnd = false
                style.blockAlignment = nil
            }
        case "hyphens", "-webkit-hyphens", "-epub-hyphens", "-moz-hyphens", "-ms-hyphens":
            if ["none", "manual", "auto"].contains(value) { style.hyphens = value }
            else if value == "inherit" || value == "unset" { style.hyphens = ctx.parent.hyphens }
            else if value == "initial" { style.hyphens = "manual" }
        case "overflow-wrap", "word-wrap":
            if ["normal", "break-word", "anywhere"].contains(value) { style.overflowWrap = value }
        case "word-break":
            if ["normal", "break-all", "keep-all", "break-word"].contains(value) { style.wordBreak = value }
        case "text-align-last":
            if value == "auto" { style.textAlignLast = nil; style.textAlignLastIsEnd = false }
            else if ["left", "right", "center", "justify", "start", "end"].contains(value) {
                style.textAlignLast = cssAlignment(value)
                style.textAlignLastIsEnd = value == "end"
            }
        case "text-indent":
            switch value {
            case "inherit", "unset": style.textIndent = ctx.parent.textIndent
            case "initial": style.textIndent = .initial
            default: if let indent = CSSTextIndent.declaration(value) { style.textIndent = indent }
            }
        case "line-height":
            if value == "inherit" || value == "unset" {
                style.lineHeight = ctx.parent.lineHeight
                style.lineHeightMultiplier = ctx.parent.lineHeightMultiplier
                style.pendingLineHeightLength = nil
            } else if value == "normal" || value == "initial" {
                style.lineHeight = nil
                style.lineHeightMultiplier = nil
                style.pendingLineHeightLength = nil
            } else if let unitless = Double(value), unitless.isFinite, unitless >= 0 {
                style.lineHeight = nil
                style.lineHeightMultiplier = CGFloat(unitless)
                style.pendingLineHeightLength = nil
            } else if let length = CSSLengthResolver.parse(value) {
                style.lineHeight = nil
                style.lineHeightMultiplier = nil
                style.pendingLineHeightLength = length
            }
        case "letter-spacing":
            if value == "inherit" || value == "unset" {
                style.letterSpacing = ctx.parent.letterSpacing
                style.pendingLetterSpacingLength = nil
            } else if value == "normal" || value == "initial" {
                style.letterSpacing = 0
                style.pendingLetterSpacingLength = nil
            } else if let length = CSSLengthResolver.parse(value) {
                style.letterSpacing = nil
                style.pendingLetterSpacingLength = length
            }
        case "quotes":
            if value == "inherit" || value == "unset" {
                style.quotes = ctx.parent.quotes
            } else if let quotes = QuoteMarks.parse(preserved) {
                style.quotes = quotes
            }
        case "text-decoration-line":
            switch value {
            case "inherit": style.textDecorationLine = ctx.parent.textDecorationLine
            case "initial", "unset": style.textDecorationLine = []
            default: if let lines = TextDecorationValue.lines(value) { style.textDecorationLine = lines }
            }
        case "text-decoration-style":
            switch value {
            case "inherit": style.textDecorationStyle = ctx.parent.textDecorationStyle
            case "initial", "unset": style.textDecorationStyle = .solid
            default: if let parsed = TextDecorationValue.style(value) { style.textDecorationStyle = parsed }
            }
        case "text-decoration-color":
            switch value {
            case "inherit": style.textDecorationColor = ctx.parent.textDecorationColor
            case "initial", "unset": style.textDecorationColor = nil
            default: if let parsed = decorationColorToken(value) { style.textDecorationColor = parsed }
            }
        case "text-decoration-thickness":
            switch value {
            case "inherit": style.textDecorationThickness = ctx.parent.textDecorationThickness
            case "initial", "unset": style.textDecorationThickness = .auto
            default: if let parsed = TextDecorationValue.thickness(value) { style.textDecorationThickness = parsed }
            }
        case "text-decoration":
            switch value {
            case "inherit":
                style.textDecorationLine = ctx.parent.textDecorationLine
                style.textDecorationStyle = ctx.parent.textDecorationStyle
                style.textDecorationColor = ctx.parent.textDecorationColor
                style.textDecorationThickness = ctx.parent.textDecorationThickness
            case "initial", "unset":
                style.textDecorationLine = []
                style.textDecorationStyle = .solid
                style.textDecorationColor = nil
                style.textDecorationThickness = .auto
            default:
                guard let parsed = TextDecorationValue.shorthand(components(preserved), color: { decorationColorToken($0.lowercased()) })
                else { break }
                style.textDecorationLine = parsed.lines
                style.textDecorationStyle = parsed.style
                style.textDecorationColor = parsed.color
                style.textDecorationThickness = parsed.thickness
            }
        case "text-underline-offset":
            switch value {
            case "inherit", "unset": style.textUnderlineOffset = ctx.parent.textUnderlineOffset
            case "initial": style.textUnderlineOffset = .auto
            default:
                if let length = CSSLengthResolver.parse(value) {
                    // A font-relative offset inherits as an absolute length.
                    switch length {
                    case .em, .rem, .pt:
                        style.textUnderlineOffset = CSSLengthResolver.resolve(length, emBase: style.fontSize,
                            remBase: ctx.rootFontSize, percentBase: 0).map { .px($0) } ?? length
                    default: style.textUnderlineOffset = length
                    }
                }
            }
        case "text-underline-position":
            switch value {
            case "inherit", "unset": style.textUnderlinePosition = ctx.parent.textUnderlinePosition
            case "initial": style.textUnderlinePosition = TextUnderlinePosition()
            default: if let parsed = TextDecorationValue.underlinePosition(value) { style.textUnderlinePosition = parsed }
            }
        case "text-emphasis-style", "-webkit-text-emphasis-style", "-epub-text-emphasis-style":
            switch value {
            case "inherit", "unset": style.textEmphasisStyle = ctx.parent.textEmphasisStyle
            case "initial": style.textEmphasisStyle = nil
            default: if let parsed = TextEmphasisValue.style(preserved) { style.textEmphasisStyle = parsed }
            }
        case "text-emphasis-color", "-webkit-text-emphasis-color", "-epub-text-emphasis-color":
            switch value {
            case "inherit", "unset": style.textEmphasisColor = ctx.parent.textEmphasisColor
            case "initial": style.textEmphasisColor = nil
            default: if let parsed = decorationColorToken(value) { style.textEmphasisColor = parsed }
            }
        case "text-emphasis-position", "-webkit-text-emphasis-position", "-epub-text-emphasis-position":
            switch value {
            case "inherit", "unset": style.textEmphasisPosition = ctx.parent.textEmphasisPosition
            case "initial": style.textEmphasisPosition = TextEmphasisPosition()
            default: if let parsed = TextEmphasisValue.position(value) { style.textEmphasisPosition = parsed }
            }
        case "text-emphasis", "-webkit-text-emphasis", "-epub-text-emphasis":
            switch value {
            case "inherit", "unset":
                style.textEmphasisStyle = ctx.parent.textEmphasisStyle
                style.textEmphasisColor = ctx.parent.textEmphasisColor
            case "initial":
                style.textEmphasisStyle = nil
                style.textEmphasisColor = nil
            default:
                guard let parsed = TextEmphasisValue.shorthand(components(preserved), color: { decorationColorToken($0.lowercased()) })
                else { break }
                style.textEmphasisStyle = parsed.style
                style.textEmphasisColor = parsed.color
            }
        case "text-decoration-skip-ink":
            switch value {
            case "inherit", "unset": style.textDecorationSkipsInk = ctx.parent.textDecorationSkipsInk
            case "initial", "auto", "all": style.textDecorationSkipsInk = true
            case "none": style.textDecorationSkipsInk = false
            default: break
            }
        case "white-space":
            switch value {
            case "normal": style.whiteSpace = .normal
            case "nowrap": style.whiteSpace = .nowrap
            case "pre": style.whiteSpace = .pre
            case "pre-wrap": style.whiteSpace = .preWrap
            case "pre-line": style.whiteSpace = .preLine
            default: break
            }
        case "ruby-align", "-epub-ruby-align", "-webkit-ruby-align":
            style.rubyAlign = RubyAlignment.parse(value)
        case "ruby-position", "-epub-ruby-position", "-webkit-ruby-position":
            style.rubyPosition = RubyPosition.parse(value)
        case "ruby-merge", "-epub-ruby-merge", "-webkit-ruby-merge":
            style.rubyMerge = RubyMerge.parse(value)
        case "text-combine-upright", "-webkit-text-combine-upright", "-epub-text-combine-horizontal",
             "-ms-text-combine-horizontal", "-webkit-text-combine", "-epub-text-combine":
            // Inherited, with no user-agent value: `revert` is `unset`.
            if ["inherit", "unset", "revert", "revert-layer"].contains(value) {
                style.textCombineUpright = ctx.parent.textCombineUpright
            }
            else if value == "initial" { style.textCombineUpright = .none }
            else {
                // A value it does not know is ignored, and the one before it stands, as
                // WKWebView (iOS 27.2) treats `digits 5` after `all`.
                let parsed = key == "-webkit-text-combine" || key == "-epub-text-combine"
                    ? TextCombineUpright.parseLegacy(value) : TextCombineUpright.parse(value)
                if parsed.isSupported { style.textCombineUpright = parsed }
            }
        case "width": if let l = Self.inlineAxisLength(value) { style.width = l }
        case "height":
            if let l = CSSLengthResolver.parse(value) {
                style.height = l
                markHeightAuthored(&style)
            }
        case "transform", "-webkit-transform":
            style.transformRotate = Self.parseTransformRotate(value)
        // A limit's `none` (a minimum's `auto`) lifts an earlier one; a value it cannot read
        // is ignored and the earlier one stands, as WKWebView (iOS 27.2) keeps `max-height: 20px`
        // past `max-height: bogus`.
        case "min-height":
            if let length = Self.sizeLimit(value, none: "auto", inherited: ctx.parent.minHeight, parse: CSSLengthResolver.parse) {
                style.minHeight = length
            }
        case "max-height":
            if let length = Self.sizeLimit(value, none: "none", inherited: ctx.parent.maxHeight, parse: CSSLengthResolver.parse) {
                style.maxHeight = length
            }
        case "max-width":
            if let length = Self.sizeLimit(value, none: "none", inherited: ctx.parent.maxWidth, parse: Self.inlineAxisLength) {
                style.maxWidth = length
            }
        case "max-inline-size":
            // `none` lifts an earlier limit on the same side; an unparseable value is dropped.
            let length = value == "none" ? nil : CSSLengthResolver.parse(value)
            guard value == "none" || length != nil else { break }
            if ctx.writingMode == .horizontal { style.maxWidth = length } else { style.maxHeight = length }
        case "min-width":
            if let length = Self.sizeLimit(value, none: "auto", inherited: ctx.parent.minWidth, parse: CSSLengthResolver.parse) {
                style.minWidth = length
            }
        case "min-inline-size":
            let length = value == "auto" ? nil : CSSLengthResolver.parse(value)
            guard value == "auto" || length != nil else { break }
            if ctx.writingMode == .horizontal { style.minWidth = length } else { style.minHeight = length }
        case "margin": applyMarginShorthand(value, to: &style)
        case "margin-top": if let l = CSSLengthResolver.parse(value) { style.marginTop = l }
        case "margin-right": if let l = Self.inlineAxisLength(value) { style.marginRight = l }
        case "margin-bottom": if let l = CSSLengthResolver.parse(value) { style.marginBottom = l }
        case "margin-left": if let l = Self.inlineAxisLength(value) { style.marginLeft = l }
        case "padding":
            // A function's arguments stay one component (`calc(1em + 2px)`), as in `margin`;
            // left and right take a `calc()`, as their longhands do.
            let components = components(value)
            assignPadding(components.map { CSSLengthResolver.parse($0) }, sides: components.map(inlineAxisLength),
                          to: &style)
        case "padding-top": if let l = CSSLengthResolver.parse(value) { style.paddingTop = l }
        case "padding-right": if let l = Self.inlineAxisLength(value) { style.paddingRight = l }
        case "padding-bottom": if let l = CSSLengthResolver.parse(value) { style.paddingBottom = l }
        case "padding-left": if let l = Self.inlineAxisLength(value) { style.paddingLeft = l }
        case "border-top-width": if let length = borderLength(value) { style.pendingBorderTopWidth = length }
        case "border-right-width": if let length = borderLength(value) { style.pendingBorderRightWidth = length }
        case "border-bottom-width": if let length = borderLength(value) { style.pendingBorderBottomWidth = length }
        case "border-left-width": if let length = borderLength(value) { style.pendingBorderLeftWidth = length }
        case "border-width": applyBorderWidthShorthand(value, to: &style)
        case "border":
            // `border: <width> <style> <color>` shorthand. Width + color + style.
            // A colour left out resets to `currentColor`, as a shorthand resets
            // every longhand it omits.
            var color: PlatformColor? = nil
            for part in components(value) {
                if let length = borderLength(part) {
                    style.pendingBorderTopWidth = length; style.pendingBorderRightWidth = length
                    style.pendingBorderBottomWidth = length; style.pendingBorderLeftWidth = length
                } else if let token = borderColorToken(part) {
                    color = token
                } else if BorderStyle.from(cssRaw: part) != .solid || isBorderStyleKeyword(part) {
                    let s = BorderStyle.from(cssRaw: part)
                    style.borderTopStyle = s; style.borderRightStyle = s
                    style.borderBottomStyle = s; style.borderLeftStyle = s
                }
            }
            style.borderTopColor = color; style.borderRightColor = color
            style.borderBottomColor = color; style.borderLeftColor = color
        case "border-top": applyBorderSideShorthand(part: value, style: &style, side: "top")
        case "border-right": applyBorderSideShorthand(part: value, style: &style, side: "right")
        case "border-bottom": applyBorderSideShorthand(part: value, style: &style, side: "bottom")
        case "border-left": applyBorderSideShorthand(part: value, style: &style, side: "left")
        case "border-style": applyBorderStyleShorthand(value, to: &style)
        case "border-top-style": style.borderTopStyle = BorderStyle.from(cssRaw: value)
        case "border-right-style": style.borderRightStyle = BorderStyle.from(cssRaw: value)
        case "border-bottom-style": style.borderBottomStyle = BorderStyle.from(cssRaw: value)
        case "border-left-style": style.borderLeftStyle = BorderStyle.from(cssRaw: value)
        case "border-color":
            let tokens = components(value).map(borderColorToken)
            guard (1...4).contains(tokens.count), tokens.allSatisfy({ $0 != nil }) else { break }
            let colors = tokens.map { $0! }
            func c(_ i: Int) -> PlatformColor? { colors[i] }
            switch colors.count {
            case 1: style.borderTopColor = c(0); style.borderRightColor = c(0); style.borderBottomColor = c(0); style.borderLeftColor = c(0)
            case 2: style.borderTopColor = c(0); style.borderRightColor = c(1); style.borderBottomColor = c(0); style.borderLeftColor = c(1)
            case 3: style.borderTopColor = c(0); style.borderRightColor = c(1); style.borderBottomColor = c(2); style.borderLeftColor = c(1)
            default: style.borderTopColor = c(0); style.borderRightColor = c(1); style.borderBottomColor = c(2); style.borderLeftColor = c(3)
            }
        case "border-top-color": if let token = borderColorToken(value) { style.borderTopColor = token }
        case "border-right-color": if let token = borderColorToken(value) { style.borderRightColor = token }
        case "border-bottom-color": if let token = borderColorToken(value) { style.borderBottomColor = token }
        case "border-left-color": if let token = borderColorToken(value) { style.borderLeftColor = token }
        case "border-radius": if let length = borderLength(value) { style.pendingBorderRadius = length }
        case "background":
            if let c = parseColor(shorthandBackgroundColor(value)) { style.backgroundColor = c }
            applyBackgroundShorthandLayer(preserved, to: &style)
        default:
            break // unimplemented properties are ignored (Phase 1)
        }
    }

    /// A `font-family` list's names, unquoted.
    fileprivate static func fontFamilyList(_ value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'"))) }
    }

    fileprivate static func applyMarginShorthand(_ value: String, to style: inout ComputedStyle) {
        // A function's arguments stay one component: `calc(1em + 2px) 0` is two values. Each
        // side reads its value as its longhand does: left and right take a `calc()`.
        let components = components(value)
        let parts = components.map(CSSLengthResolver.parse)
        let sides = components.map(inlineAxisLength)
        switch parts.count {
        case 1:
            if let v = parts[0] { style.marginTop = v; style.marginBottom = v }
            if let v = sides[0] { style.marginRight = v; style.marginLeft = v }
        case 2:
            if let v = parts[0] { style.marginTop = v; style.marginBottom = v }
            if let v = sides[1] { style.marginLeft = v; style.marginRight = v }
        case 3:
            if let v = parts[0] { style.marginTop = v }
            if let v = sides[1] { style.marginLeft = v; style.marginRight = v }
            if let v = parts[2] { style.marginBottom = v }
        case 4:
            if let v = parts[0] { style.marginTop = v }
            if let v = sides[1] { style.marginRight = v }
            if let v = parts[2] { style.marginBottom = v }
            if let v = sides[3] { style.marginLeft = v }
        default: break
        }
    }

    /// `parts` read as top and bottom read a length, `sides` as left and right do.
    fileprivate static func assignPadding(_ parts: [CSSLength?], sides: [CSSLength?], to style: inout ComputedStyle) {
        guard !parts.isEmpty else { return }
        func value(_ i: Int) -> CSSLength { if let v = parts[i] { return v }; return .px(0) }
        func side(_ i: Int) -> CSSLength { if let v = sides[i] { return v }; return .px(0) }
        switch parts.count {
        case 1: style.paddingTop = value(0); style.paddingRight = side(0); style.paddingBottom = value(0); style.paddingLeft = side(0)
        case 2: style.paddingTop = value(0); style.paddingRight = side(1); style.paddingBottom = value(0); style.paddingLeft = side(1)
        case 3: style.paddingTop = value(0); style.paddingRight = side(1); style.paddingBottom = value(2); style.paddingLeft = side(1)
        default: style.paddingTop = value(0); style.paddingRight = side(1); style.paddingBottom = value(2); style.paddingLeft = side(3)
        }
    }

    fileprivate static func borderLength(_ value: String) -> CSSLength? {
        guard let length = CSSLengthResolver.parse(value) else { return nil }
        // Percentages are invalid for border-width. Percentage border-radius
        // needs final border-box axes and remains outside the current typed
        // radius model; never turn either form into a magic 400pt-based value.
        if case .percent = length { return nil }
        if case .auto = length { return nil }
        return length
    }

    /// Degrees for a bare `rotate(<angle>)` transform — the only parsed
    /// function. Anything else (lists, scale/translate/matrix) computes to
    /// none rather than being half-applied.
    /// `top`/`right`/`bottom`/`left`: nil for `auto`; an unparseable value is
    /// dropped and leaves what was there.
    /// A length of a property measured along the inline axis, whose percentages layout
    /// resolves against the containing block's width: these take `calc()` too
    /// (`BrowserLayoutCapabilityScanner.takesCalc`).
    fileprivate static func inlineAxisLength(_ value: String) -> CSSLength? {
        CSSLengthResolver.parse(value) ?? CSSLengthResolver.parseCalc(value)
    }

    /// A `min-`/`max-` size: `.some(nil)` lifts the limit (`none`, a minimum's `auto`, the
    /// initial value), nil ignores a value it cannot read.
    fileprivate static func sizeLimit(_ value: String, none: String, inherited: CSSLength?,
                                      parse: (String) -> CSSLength?) -> CSSLength?? {
        switch value {
        case none, "initial", "unset", "revert", "revert-layer": return .some(nil)
        case "inherit": return .some(inherited)
        default: return parse(value).map { .some($0) }
        }
    }

    /// A `gap` value; `normal` is no gap in a flex container.
    fileprivate static func gapLength(_ value: String) -> CSSLength? {
        if value == "normal" { return .px(0) }
        guard let length = CSSLengthResolver.parse(value) else { return nil }
        if case .auto = length { return nil }
        return length
    }

    /// A `flex-basis` value, nil when it is not one. `auto` and `content` have
    /// no length: the item's own size.
    fileprivate static func flexBasis(_ value: String) -> (length: CSSLength?, isAuto: Bool)? {
        if value == "auto" || value == "content" { return (nil, true) }
        guard let length = CSSLengthResolver.parse(value) else { return nil }
        if case .auto = length { return (nil, true) }
        return (length, false)
    }

    /// `flex: none | auto | initial | <grow> <shrink>? <basis>?` (CSS Flexbox §7.1.1).
    fileprivate static func applyFlexShorthand(_ value: String, to style: inout ComputedStyle) {
        var flex = style.flex
        switch value {
        case "none": flex.grow = 0; flex.shrink = 0; flex.basis = nil
        case "auto": flex.grow = 1; flex.shrink = 1; flex.basis = nil
        case "initial", "unset": flex.grow = 0; flex.shrink = 1; flex.basis = nil
        default:
            var numbers: [CGFloat] = []
            var basis: (length: CSSLength?, isAuto: Bool)?
            for part in components(value) {
                // A unitless number is a factor until two are read; then `0` is the basis.
                if let number = Double(part), number >= 0, numbers.count < 2 {
                    numbers.append(CGFloat(number))
                } else if let parsed = flexBasis(part) {
                    basis = parsed
                } else {
                    return
                }
            }
            guard !numbers.isEmpty || basis != nil else { return }
            // With a factor and no basis the basis is 0: `flex: 1` shares the line evenly.
            flex.grow = numbers.first ?? 1
            flex.shrink = numbers.count > 1 ? numbers[1] : 1
            if let basis { flex.basis = basis.length } else { flex.basis = .px(0) }
        }
        style.flex = flex
    }

    fileprivate static func inset(_ value: String, current: CSSLength?, takesCalc: Bool = false) -> CSSLength? {
        guard let length = CSSLengthResolver.parse(value) ?? (takesCalc ? CSSLengthResolver.parseCalc(value) : nil)
        else { return current }
        return length == .auto ? nil : length
    }

    fileprivate static func parseTransformRotate(_ value: String) -> CGFloat? {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = #"^rotate\(\s*(-?(?:\d+\.?\d*|\.\d+))(deg|rad|turn)?\s*\)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let amountRange = Range(match.range(at: 1), in: s),
              let amount = Double(s[amountRange]) else { return nil }
        let unit = match.range(at: 2).location != NSNotFound
            ? Range(match.range(at: 2), in: s).map { String(s[$0]) } : nil
        switch unit {
        case nil, "deg": return CGFloat(amount)
        case "rad": return CGFloat(amount * 180 / .pi)
        case "turn": return CGFloat(amount * 360)
        default: return nil
        }
    }

    fileprivate static func applyBorderWidthShorthand(
        _ value: String,
        to style: inout ComputedStyle
    ) {
        let widths = components(value).map(borderLength)
        guard !widths.isEmpty else { return }
        func w(_ i: Int) -> CSSLength? { widths[min(i, widths.count - 1)] }
        switch widths.count {
        case 1: style.pendingBorderTopWidth = w(0); style.pendingBorderRightWidth = w(0); style.pendingBorderBottomWidth = w(0); style.pendingBorderLeftWidth = w(0)
        case 2: style.pendingBorderTopWidth = w(0); style.pendingBorderRightWidth = w(1); style.pendingBorderBottomWidth = w(0); style.pendingBorderLeftWidth = w(1)
        case 3: style.pendingBorderTopWidth = w(0); style.pendingBorderRightWidth = w(1); style.pendingBorderBottomWidth = w(2); style.pendingBorderLeftWidth = w(1)
        default: style.pendingBorderTopWidth = w(0); style.pendingBorderRightWidth = w(1); style.pendingBorderBottomWidth = w(2); style.pendingBorderLeftWidth = w(3)
        }
    }

    fileprivate static func shorthandBackgroundColor(_ value: String) -> String {
        components(value)
            .first { $0.hasPrefix("#") || $0.hasPrefix("rgb") || $0.hasPrefix("hsl") }
            ?? ""
    }

    /// True for border-style keywords so `border: 1px dotted #3a4431` can
    /// distinguish the style word from width/color tokens.
    fileprivate static func isBorderStyleKeyword(_ part: String) -> Bool {
        switch part.lowercased() {
        case "solid", "dotted", "dashed", "double", "none", "hidden", "groove", "ridge", "inset", "outset":
            return true
        default:
            return false
        }
    }

    /// A decoration colour: `.some(nil)` for `currentColor`, clear for
    /// `transparent`, nil for a token that is not a colour.
    fileprivate static func decorationColorToken(_ part: String) -> PlatformColor?? {
        if part == "transparent" { return .some(.clear) }
        return borderColorToken(part)
    }

    /// A border colour: `.some(nil)` for `currentColor`, nil for a token that
    /// is not a colour.
    fileprivate static func borderColorToken(_ part: String) -> PlatformColor?? {
        if part.lowercased() == "currentcolor" { return .some(nil) }
        return parseColor(part).map { .some($0) }
    }

    /// A value's space-separated components, keeping a function's arguments
    /// (`rgb(0, 0, 0)`) in one.
    static func components(_ value: String) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        for character in value {
            switch character {
            case "(": depth += 1; current.append(character)
            case ")": depth = max(0, depth - 1); current.append(character)
            case " ", "\t", "\n", "\r":
                if depth > 0 { current.append(character) }
                else if !current.isEmpty { result.append(current); current = "" }
            default: current.append(character)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The longhands of a logical two-sided shorthand: `margin-block`,
    /// `margin-inline`, `padding-block`, `padding-inline` and
    /// `border-{block,inline}-{width,style,color}` take a start and an
    /// optional end value; `border-block` and `border-inline` give both sides
    /// the same `border-*` value. nil for any other property.
    fileprivate static func logicalShorthandLonghands(key: String, value: String) -> [(String, String)]? {
        switch key {
        case "margin-block", "margin-inline", "padding-block", "padding-inline",
             "border-block-width", "border-inline-width", "border-block-style",
             "border-inline-style", "border-block-color", "border-inline-color":
            let parts = components(value)
            guard (1...2).contains(parts.count) else { return [] }
            let segments = key.split(separator: "-").map(String.init)
            let base = segments[0] == "border"
                ? "border-\(segments[1])-%@-\(segments[2])"
                : "\(segments[0])-\(segments[1])-%@"
            return [(base.replacingOccurrences(of: "%@", with: "start"), parts[0]),
                    (base.replacingOccurrences(of: "%@", with: "end"), parts.count == 2 ? parts[1] : parts[0])]
        case "border-block", "border-inline":
            return [("\(key)-start", value), ("\(key)-end", value)]
        default:
            return nil
        }
    }

    fileprivate static func applyBorderStyleShorthand(_ value: String, to style: inout ComputedStyle) {
        let styles = value.split(separator: " ").map(String.init).map { BorderStyle.from(cssRaw: $0) }
        guard !styles.isEmpty else { return }
        func s(_ i: Int) -> BorderStyle { styles[min(i, styles.count - 1)] }
        switch styles.count {
        case 1: style.borderTopStyle = s(0); style.borderRightStyle = s(0); style.borderBottomStyle = s(0); style.borderLeftStyle = s(0)
        case 2: style.borderTopStyle = s(0); style.borderRightStyle = s(1); style.borderBottomStyle = s(0); style.borderLeftStyle = s(1)
        case 3: style.borderTopStyle = s(0); style.borderRightStyle = s(1); style.borderBottomStyle = s(2); style.borderLeftStyle = s(1)
        default: style.borderTopStyle = s(0); style.borderRightStyle = s(1); style.borderBottomStyle = s(2); style.borderLeftStyle = s(3)
        }
    }

    /// `border-top: <width> <style> <color>` side shorthand.
    fileprivate static func applyBorderSideShorthand(
        part value: String,
        style: inout ComputedStyle,
        side: String
    ) {
        // The side's colour alone; one left out resets to `currentColor`.
        var color: PlatformColor? = nil
        defer {
            switch side {
            case "top": style.borderTopColor = color
            case "right": style.borderRightColor = color
            case "bottom": style.borderBottomColor = color
            default: style.borderLeftColor = color
            }
        }
        for part in components(value) {
            if let length = borderLength(part) {
                switch side {
                case "top": style.pendingBorderTopWidth = length
                case "right": style.pendingBorderRightWidth = length
                case "bottom": style.pendingBorderBottomWidth = length
                default: style.pendingBorderLeftWidth = length
                }
            } else if let token = borderColorToken(part) {
                color = token
            } else if isBorderStyleKeyword(part) {
                let s = BorderStyle.from(cssRaw: part)
                switch side {
                case "top": style.borderTopStyle = s
                case "right": style.borderRightStyle = s
                case "bottom": style.borderBottomStyle = s
                default: style.borderLeftStyle = s
                }
            }
        }
    }

    /// Extracts `url(...)` from a background declaration; returns the raw source
    /// (quotes stripped). nil when no url() is present.
    /// Not fileprivate: `EPUBBrowserLayoutResourceAdapter` prefetches the root
    /// background with the SAME parser, so the fetched key can never disagree
    /// with the source the style tree resolves.
    static func parseBackgroundImageSource(_ value: String) -> String? {
        // Case-insensitive on the FUNCTION NAME only (CSS function names are
        // case-insensitive), while the payload keeps the authored case — it is
        // a path. Callers pass the unfolded declaration value for that reason.
        guard let range = value.range(of: "url(", options: .caseInsensitive) else { return nil }
        let rest = value[range.upperBound...]
        guard let close = rest.firstIndex(of: ")") else { return nil }
        var source = String(rest[..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        source = source.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return source.isEmpty ? nil : source
    }

    /// The image half of the `background` shorthand: `<image> || <position>
    /// [ / <size> ]? || <repeat> || <attachment>`. A shorthand sets every
    /// longhand, so whatever it leaves out goes back to its initial value. A
    /// value with neither an image nor `none` (a bare colour) leaves the
    /// layer alone, as this engine's colour half does.
    fileprivate static func applyBackgroundShorthandLayer(_ preserved: String, to style: inout ComputedStyle) {
        let source = parseBackgroundImageSource(preserved)
        var rest = preserved
        if let open = rest.range(of: "url(", options: .caseInsensitive),
           let close = rest[open.upperBound...].firstIndex(of: ")") {
            rest.removeSubrange(open.lowerBound...close)
        }
        let tokens = components(rest.lowercased().replacingOccurrences(of: "/", with: " / "))
        guard source != nil || tokens.contains("none") else { return }
        var layer = BackgroundImageStyle(source: "")
        var position: [String] = []
        var size: [String] = []
        var repeats: [String] = []
        var afterSlash = false
        for token in tokens {
            switch token {
            case "/": afterSlash = true
            case "repeat", "repeat-x", "repeat-y", "no-repeat", "space", "round": repeats.append(token)
            case "fixed": layer.attachment = .fixed
            case "scroll", "local", "none": break
            case "cover", "contain": size.append(token)
            case "left", "right", "top", "bottom", "center": position.append(token)
            default:
                guard CSSLengthResolver.parse(token) != nil else { continue }   // a colour
                if afterSlash { size.append(token) } else { position.append(token) }
            }
        }
        if let axes = parseBackgroundRepeat(repeats) { layer.repeatsX = axes.x; layer.repeatsY = axes.y }
        if let parsed = parseBackgroundPosition(position) { layer.positionX = parsed.x; layer.positionY = parsed.y }
        if let parsed = parseBackgroundSize(size.joined(separator: " ")) { layer.size = parsed }
        style.backgroundImageSource = source
        style.backgroundLayer = layer
    }

    /// `cover | contain | [ <length-percentage> | auto ]{1,2}`; a single value
    /// is the width and leaves the height `auto`. nil = not a size.
    fileprivate static func parseBackgroundSize(_ value: String) -> BackgroundImageStyle.BackgroundSize? {
        let parts = components(value.lowercased())
        guard let first = parts.first, parts.count <= 2 else { return nil }
        if parts.count == 1 {
            if first == "cover" { return .cover }
            if first == "contain" { return .contain }
        }
        guard let width = CSSLengthResolver.parse(first) else { return nil }
        var height = CSSLength.auto
        if parts.count == 2 {
            guard let parsed = CSSLengthResolver.parse(parts[1]) else { return nil }
            height = parsed
        }
        if width == .auto, height == .auto { return .auto }
        return .explicit(width: width, height: height)
    }

    /// `repeat-x | repeat-y | [ repeat | no-repeat | space | round ]{1,2}`.
    /// `space` and `round` tile like `repeat`: the image still fills the axis,
    /// without their spacing or rescaling. nil = not a repeat value.
    fileprivate static func parseBackgroundRepeat(_ parts: [String]) -> (x: Bool, y: Bool)? {
        func repeats(_ keyword: String) -> Bool? {
            switch keyword {
            case "repeat", "space", "round": return true
            case "no-repeat": return false
            default: return nil
            }
        }
        switch parts.count {
        case 1:
            if parts[0] == "repeat-x" { return (true, false) }
            if parts[0] == "repeat-y" { return (false, true) }
            guard let both = repeats(parts[0]) else { return nil }
            return (both, both)
        case 2:
            guard let x = repeats(parts[0]), let y = repeats(parts[1]) else { return nil }
            return (x, y)
        default:
            return nil
        }
    }

    /// CSS `<position>` in its one- to four-value forms. One value leaves the
    /// other axis centred; `top`/`bottom` name the vertical axis wherever they
    /// stand; a keyword may carry an offset from its edge (`right 1em bottom
    /// 10%`). nil = not a position.
    fileprivate static func parseBackgroundPosition(_ parts: [String]) -> (x: BackgroundImageStyle.BackgroundPosition, y: BackgroundImageStyle.BackgroundPosition)? {
        typealias Position = BackgroundImageStyle.BackgroundPosition
        guard (1...4).contains(parts.count) else { return nil }
        func plain(_ token: String) -> Position? {
            guard let length = CSSLengthResolver.parse(token), length != .auto else { return nil }
            if case .percent(let fraction) = length { return .percent(fraction) }
            return .length(length, fromEnd: false)
        }
        let horizontal = ["left": CGFloat(0), "right": 1]
        let vertical = ["top": CGFloat(0), "bottom": 1]
        if parts.count <= 2 {
            func value(_ token: String, edges: [String: CGFloat]) -> Position? {
                if let edge = edges[token] { return .percent(edge) }
                return token == "center" ? .percent(0.5) : plain(token)
            }
            var first = parts[0]
            var second = parts.count == 2 ? parts[1] : "center"
            // `top left`, `center left`, a lone `bottom`: the keyword names its axis.
            if vertical[first] != nil || horizontal[second] != nil { swap(&first, &second) }
            guard let x = value(first, edges: horizontal), let y = value(second, edges: vertical) else { return nil }
            return (x, y)
        }
        // Three or four values: each edge keyword may be followed by its offset.
        var x: Position?, y: Position?
        var index = 0
        while index < parts.count {
            let token = parts[index]
            index += 1
            var offset: CSSLength?
            if index < parts.count, horizontal[parts[index]] == nil, vertical[parts[index]] == nil, parts[index] != "center" {
                guard let length = CSSLengthResolver.parse(parts[index]), length != .auto else { return nil }
                offset = length
                index += 1
            }
            func edge(_ fraction: CGFloat) -> Position {
                guard let offset else { return .percent(fraction) }
                return .length(offset, fromEnd: fraction == 1)
            }
            if let fraction = horizontal[token] { guard x == nil else { return nil }; x = edge(fraction) }
            else if let fraction = vertical[token] { guard y == nil else { return nil }; y = edge(fraction) }
            else if token == "center", offset == nil { if x == nil { x = .percent(0.5) } else if y == nil { y = .percent(0.5) } else { return nil } }
            else { return nil }
        }
        return (x ?? .percent(0.5), y ?? .percent(0.5))
    }

    /// Absolute keywords keep WebKit's proportions (its sizes at the default
    /// 16px `medium` are 9, 10, 13, 16, 18, 24, 32, 48; measured through
    /// `<font size>` 1–7 on iOS 27.2) about the reader's root size, so a book's
    /// `small` follows the reader's font size where WebKit's would not.
    /// `larger`/`smaller` are WebKit's ×1.2 and ÷1.2 of the parent's size
    /// (measured: `big` 20.4, `small` 14.17 in 17px text).
    fileprivate static func resolveFontSize(_ raw: String, parentSize: CGFloat, root: CGFloat) -> CGFloat? {
        switch raw {
        case "xx-small": return root * 9 / 16
        case "x-small": return root * 10 / 16
        case "small": return root * 13 / 16
        case "medium": return root
        case "large": return root * 18 / 16
        case "x-large": return root * 24 / 16
        case "xx-large": return root * 2
        case "xxx-large", "-webkit-xxx-large": return root * 3
        case "smaller": return parentSize / 1.2
        case "larger": return parentSize * 1.2
        default:
            guard let parsed = CSSLengthResolver.parse(raw) else { return nil }
            return CSSLengthResolver.resolve(parsed, emBase: parentSize, remBase: root, percentBase: parentSize)
        }
    }

    fileprivate static func cssFontWeight(_ raw: String, current: Int) -> Int {
        switch raw {
        case "normal": return 400
        case "bold": return 700
        case "bolder": return min(900, current + 100)
        case "lighter": return max(100, current - 100)
        default: return Int(raw).map { min(900, max(100, $0)) } ?? current
        }
    }

    /// `start` stays `.natural`, which each line resolves against its block's direction.
    /// `end` is the right until `resolveEndAlignments` gives it the side the element's own
    /// direction does; the keyword is what a child inherits (`textAlignIsEnd`).
    fileprivate static func cssAlignment(_ raw: String) -> NSTextAlignment {
        switch raw {
        case "left": return .left
        case "right", "end": return .right
        case "center": return .center
        case "justify": return .justified
        default: return .natural
        }
    }

    fileprivate static func parseColor(_ raw: String) -> PlatformColor? {
        if raw == "transparent" { return nil }
        if raw == "currentcolor" { return nil }
        if raw.hasPrefix("#") {
            let hex = raw.replacingOccurrences(of: "#", with: "")
            guard let value = UInt64(hex, radix: 16) else { return nil }
            switch hex.count {
            case 3:
                let r = CGFloat((value >> 8) & 0xF) / 15
                let g = CGFloat((value >> 4) & 0xF) / 15
                let b = CGFloat(value & 0xF) / 15
                return PlatformColor(red: r, green: g, blue: b, alpha: 1)
            case 6:
                let r = CGFloat((value >> 16) & 0xFF) / 255
                let g = CGFloat((value >> 8) & 0xFF) / 255
                let b = CGFloat(value & 0xFF) / 255
                return PlatformColor(red: r, green: g, blue: b, alpha: 1)
            default: return nil
            }
        }
        if raw.hasPrefix("rgb(") {
            let inner = raw.dropFirst(4).dropLast()
            let comps = inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard comps.count == 3 else { return nil }
            return PlatformColor(red: comps[0]/255, green: comps[1]/255, blue: comps[2]/255, alpha: 1)
        }
        if raw.hasPrefix("rgba(") {
            let inner = raw.dropFirst(5).dropLast()
            let comps = inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard comps.count == 4 else { return nil }
            return PlatformColor(red: comps[0]/255, green: comps[1]/255, blue: comps[2]/255, alpha: comps[3])
        }
        // CSS's values, not UIKit's: `UIColor.gray` is 127.5 and
        // `UIColor.green` is #00FF00 where CSS has 128 and #008000.
        guard let named = CSSNamedColors.table[raw] else { return nil }
        return PlatformColor(red: CGFloat(named.red) / 255, green: CGFloat(named.green) / 255,
                       blue: CGFloat(named.blue) / 255, alpha: 1)
    }
}
