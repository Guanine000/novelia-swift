import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// One chapter's markup and stylesheets, parsed once.
///
/// Admission (`evaluate`) and layout (a session built from the evaluation) used to
/// parse the chapter independently — the scanner once, the frontend again for the
/// session, and the host a third time for the body's font-scale policy. This holds
/// the one parse they now share.
///
/// Not Sendable: it keeps the DOM for the cascade, and SwiftSoup writes the DOM's
/// indexes while it is read, so two threads must never read it at once. It moves
/// between isolation domains instead. `parse(input:)` and
/// `evaluate(_:configuration:writingMode:)` run off the caller's actor and hand back a
/// value nothing else references (`sending`); the compiler refuses a transfer while
/// the sender still holds the value. A document and the evaluations made from it share
/// the DOM, so they move together.
public final class BrowserChapterDocument {
    public let input: CSSFrontendInput
    let parsed: ParsedChapter

    /// The `<body>`'s own `style` attribute, so a host's font-scale policy needs no
    /// parse of its own. Empty when there is no body or no attribute.
    public var bodyInlineStyle: String { parsed.bodyInlineStyle }

    /// The document's principal writing mode (CSS Writing Modes 3 §8): `<body>`'s
    /// `writing-mode`, inherited from `<html>`, as WebKit lays the document out. `nil`
    /// when no `writing-mode` declaration (or its `-webkit-` / `-epub-` alias) reaches
    /// either element, so the host decides the mode of an undeclared document.
    ///
    /// The engine never derives the writing mode it lays out in from CSS; the host
    /// passes one to `evaluate(configuration:writingMode:)`. This is what a host reads
    /// to choose it per document instead of once per book. It reads the declarations
    /// on those two elements only: a vertical rule on an inner element (a poem, a
    /// sidebar) does not make the document vertical. Independent of any configuration.
    public var principalWritingMode: ReaderWritingMode? { parsed.principalWritingMode }

    /// Parses the markup and every active stylesheet. Throws when the markup
    /// cannot be parsed at all; a document without a `<body>` still parses (its
    /// evaluation reports admission facts, a session built from it fails).
    public init(input: CSSFrontendInput) throws {
        self.input = input
        var metrics = LayoutMetrics()
        parsed = try CurrentCSSFrontend.parse(input: input, metrics: &metrics)
    }

    /// Parses `input` on a layout thread (`LayoutStack`) and hands the document to the
    /// caller's isolation domain. Same result as `init(input:)`, without blocking the
    /// caller's actor.
    public static func parse(input: CSSFrontendInput) async throws -> sending BrowserChapterDocument {
        try await LayoutStack.run(input) { try BrowserChapterDocument(input: $0) }
    }

    /// Evaluates `document` on a layout thread (`LayoutStack`) and hands the evaluation
    /// to the caller's isolation domain. Same result as `document.evaluate(…)`.
    ///
    /// The document and the configuration move into the evaluation (it keeps both), so
    /// the caller must not use either afterwards except through the evaluation. The
    /// configuration's closures move with it: the session built from the evaluation
    /// calls them on whichever executor it runs on.
    public static func evaluate(_ document: sending BrowserChapterDocument,
                                configuration: sending BrowserLayoutConfig,
                                writingMode: ReaderWritingMode? = nil) async -> sending BrowserChapterEvaluation {
        await LayoutStack.perform((document, configuration)) {
            $0.0.evaluate(configuration: $0.1, writingMode: writingMode)
        }
    }

    /// Styles the chapter for `configuration` and judges it for the browser engine.
    ///
    /// The computed values depend on the configuration's cascade inputs (font size,
    /// families, colors, spacing, bold, alignment, writing mode); a session built from
    /// the result must be given a configuration with the same ones
    /// (`BrowserLayoutConfig.cascadeInputs`). `writingMode` defaults to the
    /// configuration's; when given, it replaces the configuration's, because logical
    /// properties (`margin-inline-start`, …) are mapped to physical sides by the cascade.
    public func evaluate(configuration: BrowserLayoutConfig,
                         writingMode: ReaderWritingMode? = nil) -> BrowserChapterEvaluation {
        let mode = writingMode ?? configuration.writingMode
        var configuration = configuration
        configuration.writingMode = mode
        var metrics = LayoutMetrics()
        let cascade = try? CurrentCSSFrontend.cascade(parsed, config: configuration, metrics: &metrics)
        let embeds = cascade.map {
            ExternalEmbeds.collect(in: $0.result.rootNode, sources: $0.result.externalEmbedSources,
                                   config: configuration)
        }
        let externalRequests = embeds?.requests ?? []
        let capabilities = BrowserChapterAdmission.judge(
            parsed: parsed, cascade: cascade, writingMode: mode, media: configuration.mediaEnvironment,
            externalEmbeds: configuration.supportedExternalEmbeds.subtracting(embeds?.unplaceable ?? []),
            externalRequests: Dictionary(uniqueKeysWithValues: externalRequests.map { ($0.nodeID, $0.request) }),
            mediaKinds: configuration.supportedMediaKinds)
        let prepared = cascade.map {
            BrowserLayoutDocument.PreparedFrontend(result: $0.result,
                                                   stages: parsed.parseStages.merging(metrics.stages) { $0 + $1 })
        }
        return BrowserChapterEvaluation(document: self, configuration: configuration, writingMode: mode,
                                        capabilities: capabilities, preparedFrontend: prepared,
                                        backgroundImageSources: prepared.map {
                                            BoxBackgroundLayer.sources(rootElement: $0.result.rootElementStyle,
                                                                       in: $0.result.rootNode)
                                        } ?? [],
                                        externalRenderRequests: externalRequests.map(\.request))
    }
}

/// A chapter styled for one configuration, with the browser engine's verdict on it.
/// Hand it to `HTMLLayoutDocument(evaluation:)` or `BrowserLayoutSession(evaluation:)`
/// so layout starts from this style tree instead of parsing the chapter again.
///
/// Not Sendable: it keeps its document (and the DOM) and a configuration whose
/// closures belong to the host. It is used on one executor at a time and moves between
/// isolation domains as `sending`, together with its document and with every
/// evaluation `rebound(to:)` made from it, which share them.
public final class BrowserChapterEvaluation {
    public let document: BrowserChapterDocument
    /// The configuration the style tree was computed for.
    public let configuration: BrowserLayoutConfig
    public let writingMode: ReaderWritingMode
    public let capabilities: BrowserLayoutCapabilityResult
    /// `nil` when the markup has no `<body>`.
    let preparedFrontend: BrowserLayoutDocument.PreparedFrontend?

    /// Every `background-image` source the chapter's displayed elements name,
    /// once each, in document order: the page's and the elements' own. The host
    /// loads them with the chapter's pictures, before layout: a page or a scroll
    /// document looks each one up in the image loader it was made with, and draws
    /// what it finds. Collected with the style tree, so reading it costs nothing.
    public let backgroundImageSources: [String]

    /// What the host draws before layout, in document order: every displayed element
    /// of a kind `configuration.supportedExternalEmbeds` lists (`BrowserExternalRenderRequest`).
    /// Empty when the configuration lists none. Equal elements in the same style share
    /// a key and appear once for each element.
    public let externalRenderRequests: [BrowserExternalRenderRequest]

    init(document: BrowserChapterDocument, configuration: BrowserLayoutConfig, writingMode: ReaderWritingMode,
         capabilities: BrowserLayoutCapabilityResult, preparedFrontend: BrowserLayoutDocument.PreparedFrontend?,
         backgroundImageSources: [String], externalRenderRequests: [BrowserExternalRenderRequest]) {
        self.document = document
        self.configuration = configuration
        self.writingMode = writingMode
        self.capabilities = capabilities
        self.preparedFrontend = preparedFrontend
        self.backgroundImageSources = backgroundImageSources
        self.externalRenderRequests = externalRenderRequests
    }

    /// A configuration a session may use this evaluation's style tree with: the same
    /// cascade inputs, whatever its geometry, resolver or diagnostic sink.
    public func accepts(_ configuration: BrowserLayoutConfig) -> Bool {
        configuration.cascadeInputs == self.configuration.cascadeInputs
    }

    /// The same style tree and verdict under `configuration` — one that adds a font
    /// resolver, geometry or a diagnostic sink after admission. `nil` when the
    /// configuration's cascade inputs differ: that needs a new evaluation.
    public func rebound(to configuration: BrowserLayoutConfig) -> BrowserChapterEvaluation? {
        guard accepts(configuration) else { return nil }
        return BrowserChapterEvaluation(document: document, configuration: configuration, writingMode: writingMode,
                                        capabilities: capabilities, preparedFrontend: preparedFrontend,
                                        backgroundImageSources: backgroundImageSources,
                                        externalRenderRequests: externalRenderRequests)
    }
}

extension BrowserLayoutConfig {
    /// Everything the cascade reads. Two configurations with equal inputs compute
    /// the same style tree for the same chapter.
    struct CascadeInputs: Equatable {
        let rootFontSize: CGFloat
        let fontFamilies: [String]
        let textColor: PlatformColor
        let backgroundColor: PlatformColor
        let lineHeight: CGFloat?
        let lineSpacing: CGFloat
        let paragraphSpacing: CGFloat
        let letterSpacing: CGFloat
        let letterSpacesTextIndent: Bool
        let isBold: Bool
        let defaultTextAlignment: NSTextAlignment
        /// Logical properties resolve to physical sides by writing mode.
        let writingMode: ReaderWritingMode
        /// The style tree holds the converted text.
        let textConversion: String?
        /// Admission and the drawn elements follow it.
        let supportedExternalEmbeds: Set<BrowserExternalEmbedKind>
        /// Which media elements become cards.
        let supportedMediaKinds: Set<EPUBMediaKind>
    }

    var cascadeInputs: CascadeInputs {
        CascadeInputs(rootFontSize: rootFontSize, fontFamilies: fontFamilies, textColor: textColor,
                      backgroundColor: backgroundColor, lineHeight: lineHeight, lineSpacing: lineSpacing,
                      paragraphSpacing: paragraphSpacing, letterSpacing: letterSpacing,
                      letterSpacesTextIndent: letterSpacesTextIndent, isBold: isBold,
                      defaultTextAlignment: defaultTextAlignment, writingMode: writingMode,
                      textConversion: textConversion?.identifier,
                      supportedExternalEmbeds: supportedExternalEmbeds,
                      supportedMediaKinds: supportedMediaKinds)
    }
}

/// The browser engine's admission facts for one parsed chapter: the same judgments
/// `BrowserLayoutCapabilityScanner` always made, read from the shared parse and the
/// cascade's own rule matching instead of a second parse of the chapter.
enum BrowserChapterAdmission {
    static func judge(parsed: ParsedChapter,
                      cascade: (result: CSSFrontendResult, builder: ComputedStyleTreeBuilder)?,
                      writingMode: ReaderWritingMode, media: CSSMediaEnvironment,
                      externalEmbeds: Set<BrowserExternalEmbedKind> = [],
                      externalRequests: [Int: BrowserExternalRenderRequest] = [:],
                      mediaKinds: Set<EPUBMediaKind> = [.video]) -> BrowserLayoutCapabilityResult {
        func declaration(key: String, value: String) -> UnsupportedFeature? {
            // `writing-mode` is judged once, by what the cascade leaves each element
            // with (`hasElement(otherThan:)` below), not by every declaration: one that
            // is overridden, or that no element matches, changes nothing. A value the
            // cascade cannot read still rejects.
            if PrincipalWritingMode.keys.contains(key.lowercased()), PrincipalWritingMode.understands(value) {
                return nil
            }
            return BrowserLayoutCapabilityScanner.declaration(key: key, value: value, writingMode: writingMode)
        }
        var reasons: [UnsupportedFeature] = []
        var textIndentUsage: HorizontalTextIndentUsage = .none
        var fontRequests: Set<BrowserFontRequest> = []

        // DOM-level checks (script, MathML, SVG semantics).
        let doc = parsed.document
        func hasAny(_ selector: String) -> Bool {
            ((try? doc.select(selector).isEmpty()) ?? true) == false
        }
        // The tree layout builds: each element the host draws is the picture it becomes,
        // so a structure check (vertical text, ruby) judges what layout will meet. Without
        // one the cascade failed, and so will layout.
        let styleTree = cascade.map { ExternalEmbeds.replacing(in: $0.result.rootNode, requests: externalRequests) }
        // A script is never run, here or by a host's fallback, and its element
        // displays nothing: it is no reason to turn a chapter away. Nor is what it
        // would have drawn on or loaded: a `canvas` is an empty box, an `object` or
        // `embed` its picture, its fallback or an empty box. A card the reader
        // starts (a `video`, an `audio` with controls, a frame's video or web page)
        // needs a host that plays it (`EmbeddedContent`).
        if let styleTree, !EmbeddedContent.requiredMediaKinds(in: styleTree).isSubset(of: mediaKinds) {
            reasons.append(.scriptedInteractive)
        }
        // MathML and vector svg are drawn by the host when it says it can
        // (`BrowserLayoutConfig.supportedExternalEmbeds`). A prefixed `<m:math>` is
        // MathML too: the HTML parser keeps the prefix in the element's name.
        if !externalEmbeds.contains(.mathML),
           ((try? doc.getAllElements().array()) ?? []).contains(where: ExternalEmbeds.isMath) {
            reasons.append(.mathML)
        }
        let svgs = (try? doc.select("svg").array()) ?? []
        if !externalEmbeds.contains(.vectorSVG),
           svgs.contains(where: { SwiftSoupHTMLSemanticAdapter.snapshot($0).svgRenderability == .unsupportedVector }) {
            reasons.append(.unsupportedSVG)
        }

        // CSS rules: only declarations from selectors that match at least one
        // element are judged. The cascade matched every rule against every element
        // it styled; the elements it never styles (the <head> subtree, descendants of
        // a hidden element) are matched here, so the verdict covers the whole DOM
        // exactly as a scan of every element did.
        // The rules the cascade was given: those whose `@media` queries match
        // this page. `matchedRuleIndices` counts in that list.
        let rules = parsed.rules.regular.filter { $0.applies(in: media) }
        var matched = cascade?.builder.matchedRuleIndices ?? []
        let styled = cascade?.builder.styledElements ?? []
        if let elements = try? doc.getAllElements().array() {
            for element in elements where !styled.contains(ObjectIdentifier(element)) {
                for index in rules.indices where !matched.contains(index) {
                    if rules[index].selector.matches(element: element, parent: element.parent()) {
                        matched.insert(index)
                    }
                }
            }
        }
        for index in rules.indices where matched.contains(index) {
            let rule = rules[index]
            for property in rule.declarationOrder {
                guard let value = rule.declarations[property] else { continue }
                if let feature = declaration(key: property, value: value) {
                    reasons.append(feature)
                }
            }
            for property in rule.declarationOrder {
                guard let value = rule.importantDeclarations[property] else { continue }
                if let feature = declaration(key: property, value: value) {
                    reasons.append(feature)
                }
            }
        }

        if PrincipalWritingMode.hasElement(otherThan: writingMode, in: doc, rules: rules) {
            reasons.append(.verticalWritingMode)
        }

        // Element inline style attributes — always apply to this chapter.
        for element in (try? doc.select("[style]").array()) ?? [] {
            let inline = (try? element.attr("style")) ?? ""
            let decl = CSSParser.parseDeclarationBlock(inline)
            for key in decl.order {
                if let value = decl.normal[key], let reason = declaration(key: key, value: value) {
                    reasons.append(reason)
                }
            }
            for key in decl.order {
                if let value = decl.important[key], let reason = declaration(key: key, value: value) {
                    reasons.append(reason)
                }
            }
        }

        // Ruby, Float and text-indent classification use the SAME resolved cascade
        // as layout. Replaying raw declarations here gets overrides, specificity
        // and !important wrong.
        if let styleTree {
            fontRequests = BrowserLayoutCapabilityScanner.referencedFonts(in: styleTree)
            let hasRubyMarkup = hasAny("ruby, rp, rt, rb, rtc")
            if hasRubyMarkup,
               !HorizontalRubySupport.validate(styleTree, writingMode: writingMode).isSupported {
                reasons.append(.ruby)
            }
            if writingMode == .verticalRTL, !VerticalTextSupport.accepts(styleTree) {
                reasons.append(.verticalWritingMode)
            }
            BrowserLayoutCapabilityScanner.validateFloats(in: styleTree, hasFloatedAncestor: false, reasons: &reasons)
            // Table structure is judged on the resolved style tree: display
            // roles, not tag names, decide what counts as a table (author CSS
            // can assign table roles to divs, and stray cells must fall back).
            reasons.append(contentsOf: TableSupport.validate(root: styleTree))
            if !FlexSupport.accepts(styleTree, writingMode: writingMode) { reasons.append(.flexGrid) }
            if !PositionSupport.accepts(styleTree, writingMode: writingMode) { reasons.append(.positioned) }
            textIndentUsage = HorizontalTextIndentSupport.usage(in: styleTree)
            if textIndentUsage == .unsupported {
                reasons.append(.textIndent)
            }
            if ListMarkerSupport.drawsInsideMarker(in: styleTree) {
                reasons.append(.listMarker)
            }
        } else if hasAny("table, thead, tbody, tfoot, tr, td, th") {
            reasons.append(.table)
        }

        return BrowserLayoutCapabilityResult(
            supported: reasons.isEmpty,
            unsupportedFeatures: BrowserLayoutCapabilityScanner.dedupe(reasons),
            textIndentUsage: textIndentUsage,
            fontRequests: fontRequests
        )
    }
}
