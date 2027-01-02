import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// Content the engine does not draw itself. A host that can draw a kind into a picture
/// lists it in `BrowserLayoutConfig.supportedExternalEmbeds`; a chapter with a kind it
/// does not list is turned away by admission, as before.
public enum BrowserExternalEmbedKind: String, Sendable, Hashable, CaseIterable {
    /// A `<math>` element (MathML), with or without a namespace prefix (`<m:math>`).
    case mathML
    /// An `<svg>` with shapes or text in it. An svg that only wraps one picture, or
    /// draws nothing, the engine lays out itself and never asks for.
    case vectorSVG
}

/// One element of a chapter the host draws (`BrowserChapterEvaluation.externalRenderRequests`).
///
/// Before it builds a layout session, the host draws `markup` into a picture and has
/// the session's image loader return it for `sourceKey`. Layout takes the element as
/// a picture with that source, so it is laid out like an `<img>` of the picture's size
/// and holds one U+FFFC in the chapter's text, whether the host drew it, drew a
/// placeholder or found nothing: offsets do not move. With no picture for the key,
/// nothing is drawn there.
///
/// An inline picture sits on the baseline. A picture that reaches below the baseline
/// (a formula with a descender) says how far with UIKit's
/// `withBaselineOffset(fromBottom:)`: layout keeps that share of its height below the
/// baseline at any size it is laid out at.
public struct BrowserExternalRenderRequest: Sendable, Equatable {
    /// Every `sourceKey` starts with this.
    public static let sourcePrefix = "browser-embed:"

    /// The image source layout looks the picture up by. Made from the kind, the markup,
    /// the font size and the text colour, so the same formula in the same style is drawn
    /// once, and a new text colour asks for a new picture.
    public let sourceKey: String
    public let kind: BrowserExternalEmbedKind
    /// The element and its content as parsed. The chapter goes through an HTML parser:
    /// element and attribute names are lower case (`viewbox`), as an HTML parser hands
    /// SVG to its foreign-content rules, and a prefix stays (`m:math`).
    public let markup: String
    /// The element's computed font size, in points.
    public let fontSize: CGFloat
    /// The element's computed text colour (`currentColor`).
    public let textColor: Color
    /// The colour is the reader's theme colour, inherited, not one the book set: a
    /// picture drawn in it is stale once the theme changes.
    public let usesThemeTextColor: Bool
    /// Laid out as a block (`<math display="block">`, or CSS `display: block`), not in a line.
    public let isBlock: Bool
    /// What VoiceOver reads in its place: MathML's `alttext` or `aria-label`; an svg's
    /// `aria-label` or `<title>`. nil when there is none or the element is hidden from
    /// assistive technology (`aria-hidden`, `role="presentation"` / `"none"`).
    public let altText: String?
    /// The author's `width` and `height` attributes, in CSS pixels, when they are lengths.
    public let width: CGFloat?
    public let height: CGFloat?

    public struct Color: Sendable, Hashable {
        public let red: CGFloat
        public let green: CGFloat
        public let blue: CGFloat
        public let alpha: CGFloat

        public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
            self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
        }

        public var platformColor: PlatformColor {
            PlatformColor(red: red, green: green, blue: blue, alpha: alpha)
        }
    }

    public init(sourceKey: String, kind: BrowserExternalEmbedKind, markup: String, fontSize: CGFloat,
                textColor: Color, usesThemeTextColor: Bool, isBlock: Bool, altText: String?,
                width: CGFloat?, height: CGFloat?) {
        self.sourceKey = sourceKey
        self.kind = kind
        self.markup = markup
        self.fontSize = fontSize
        self.textColor = textColor
        self.usesThemeTextColor = usesThemeTextColor
        self.isBlock = isBlock
        self.altText = altText
        self.width = width
        self.height = height
    }
}

/// What the cascade keeps of an element the host may draw: the DOM is gone by layout.
struct ExternalEmbedSource: Equatable {
    let kind: BrowserExternalEmbedKind
    let markup: String
    let altText: String?
}

enum ExternalEmbeds {
    /// The kind `element` would be drawn as, if any.
    static func kind(of element: Element, semantic: HTMLDOMElementSnapshot) -> BrowserExternalEmbedKind? {
        if isMath(element) { return .mathML }
        if semantic.svgRenderability == .unsupportedVector { return .vectorSVG }
        return nil
    }

    /// `<math>` or a prefixed `<m:math>`: the HTML parser keeps the prefix in the name.
    static func isMath(_ element: Element) -> Bool {
        let name = element.tagName().lowercased()
        return name == "math" || name.hasSuffix(":math")
    }

    static func source(of element: Element, kind: BrowserExternalEmbedKind) throws -> ExternalEmbedSource {
        ExternalEmbedSource(kind: kind, markup: try serialize(element), altText: altText(of: element, kind: kind))
    }

    /// The element's outer markup without the line breaks and indentation SwiftSoup's
    /// pretty printer adds: text inside an svg `<text>` keeps its spaces.
    private static func serialize(_ element: Element) throws -> String {
        guard let settings = element.ownerDocument()?.outputSettings() else { return try element.outerHtml() }
        let pretty = settings.prettyPrint()
        settings.prettyPrint(pretty: false)
        defer { settings.prettyPrint(pretty: pretty) }
        return try element.outerHtml()
    }

    private static func altText(of element: Element, kind: BrowserExternalEmbedKind) -> String? {
        func attribute(_ name: String) -> String? {
            guard element.hasAttr(name), let value = try? element.attr(name) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func hidden(_ element: Element) -> Bool {
            element.hasAttr("aria-hidden") && ((try? element.attr("aria-hidden")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        }
        if hidden(element) || element.parents().array().contains(where: hidden) { return nil }
        if let role = attribute("role")?.lowercased(), role == "presentation" || role == "none" { return nil }
        switch kind {
        case .mathML:
            return attribute("alttext") ?? attribute("aria-label")
        case .vectorSVG:
            if let label = attribute("aria-label") { return label }
            let title = element.children().first { $0.tagName().lowercased() == "title" }
            let text = (try? title?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
    }

    /// The displayed embeds under `root` whose kind `config` supports, by node, with the
    /// request each makes. Admission (`BrowserChapterEvaluation`) and layout
    /// (`BrowserLayoutDocument`) both read this and replace them with `replacing(in:requests:)`,
    /// so the picture the host stores under a key is the one layout looks up.
    static func requests(in root: ComputedStyleNode, sources: [Int: ExternalEmbedSource],
                         config: BrowserLayoutConfig) -> [(nodeID: Int, request: BrowserExternalRenderRequest)] {
        collect(in: root, sources: sources, config: config).requests
    }

    /// `requests`, and the supported kinds of the displayed embeds that cannot become a
    /// picture: one displayed as a table part (a table cell, say), which a picture cannot
    /// stand in for. Admission turns those chapters away.
    static func collect(in root: ComputedStyleNode, sources: [Int: ExternalEmbedSource], config: BrowserLayoutConfig)
        -> (requests: [(nodeID: Int, request: BrowserExternalRenderRequest)], unplaceable: Set<BrowserExternalEmbedKind>) {
        guard !sources.isEmpty, !config.supportedExternalEmbeds.isEmpty else { return ([], []) }
        var result: [(nodeID: Int, request: BrowserExternalRenderRequest)] = []
        var unplaceable: Set<BrowserExternalEmbedKind> = []
        func visit(_ node: ComputedStyleNode) {
            guard !node.style.isHidden, node.style.display != .none else { return }
            // An anonymous box the builder wraps around an element (a table around a stray
            // cell) carries the element's node number: only the element itself is drawn.
            if let source = sources[node.nodeID], config.supportedExternalEmbeds.contains(source.kind),
               isElement(node, of: source.kind) {
                if [.inline, .block, .inlineBlock].contains(node.style.display) {
                    result.append((node.nodeID, request(for: node, source: source, config: config)))
                } else {
                    unplaceable.insert(source.kind)
                }
                return
            }
            for case .element(let child) in node.children { visit(child) }
        }
        visit(root)
        return (result, unplaceable)
    }

    private static func isElement(_ node: ComputedStyleNode, of kind: BrowserExternalEmbedKind) -> Bool {
        let name = node.tag.lowercased()
        switch kind {
        case .mathML: return name == "math" || name.hasSuffix(":math")
        case .vectorSVG: return name == "svg" || name.hasSuffix(":svg")
        }
    }

    static func requestsByNode(in root: ComputedStyleNode, sources: [Int: ExternalEmbedSource],
                               config: BrowserLayoutConfig) -> [Int: BrowserExternalRenderRequest] {
        Dictionary(uniqueKeysWithValues: requests(in: root, sources: sources, config: config)
            .map { ($0.nodeID, $0.request) })
    }

    /// The tree layout reads: each element the host draws (`requests`, by node) as the
    /// `img` it becomes. Admission judges this tree too, so a chapter it accepts is the
    /// chapter layout builds. Hidden subtrees are left as they are; nothing in them is asked for.
    /// `pictureSize`, given by layout in horizontal writing, is the size of the picture
    /// the host stored under a key: with it, a picture whose size the author did not
    /// set takes WebKit's (`picture(for:request:size:)`). Admission passes none: what
    /// it judges does not depend on a picture's size.
    static func replacing(in root: ComputedStyleNode,
                          requests: [Int: BrowserExternalRenderRequest],
                          pictureSize: ((String) -> CGSize?)? = nil) -> ComputedStyleNode {
        guard !requests.isEmpty else { return root }
        func transform(_ node: ComputedStyleNode) -> ComputedStyleNode {
            guard !node.style.isHidden, node.style.display != .none else { return node }
            if let request = requests[node.nodeID], isElement(node, of: request.kind) {
                return picture(for: node, request: request, laidOut: pictureSize != nil,
                               size: pictureSize?(request.sourceKey))
            }
            var changed = false
            let children = node.children.map { child -> StyleTreeChild in
                guard case .element(let element) = child else { return child }
                let transformed = transform(element)
                changed = changed || transformed !== element
                return .element(transformed)
            }
            guard changed else { return node }
            return ComputedStyleNode(
                tag: node.tag, semanticElement: node.semanticElement, style: node.style,
                children: children, nodeID: node.nodeID,
                linkTarget: node.linkTarget, anchorID: node.anchorID,
                listItemOrdinal: node.listItemOrdinal
            )
        }
        return transform(root)
    }

    /// The `img` an element the host draws becomes: its style, no content; the alternative
    /// text is the picture's. Measured, WKWebView iOS 27.2 (the app's fixtures S030 and
    /// S031), where its size is not set:
    /// - a block formula is as wide as its line, its formula centred: given `size`, the
    ///   picture spans the line at its own height and is drawn centred, scaled down
    ///   only when wider than the line;
    /// - an svg without `width` and `height` attributes is as wide as its line, its
    ///   height in the viewBox's proportions (CSS 2.1 §10.3.2), not the viewBox's width.
    /// `laidOut` is false for admission, which takes the style as it is; `size` is the
    /// picture's, when the host drew one.
    static func picture(for node: ComputedStyleNode, request: BrowserExternalRenderRequest,
                        laidOut: Bool = false, size: CGSize? = nil) -> ComputedStyleNode {
        var attributes: [String: String] = ["src": request.sourceKey]
        if let alt = request.altText { attributes["alt"] = alt }
        var style = node.style
        if laidOut, style.width == .auto, style.height == .auto {
            switch request.kind {
            case .mathML:
                if request.isBlock, let size, size.height > 0 {
                    style.width = .percent(1)
                    style.height = .px(size.height)
                    style.objectFit = .scaleDown
                }
            case .vectorSVG:
                if request.width == nil, request.height == nil { style.width = .percent(1) }
            }
        }
        return ComputedStyleNode(
            tag: "img",
            semanticElement: HTMLDOMElementSnapshot(
                semanticPath: node.semanticElement?.semanticPath ?? "", tagName: "img",
                namespace: node.semanticElement?.namespace, attributes: attributes, svgRenderability: nil
            ),
            style: style, children: [], nodeID: node.nodeID,
            linkTarget: node.linkTarget, anchorID: node.anchorID,
            listItemOrdinal: node.listItemOrdinal
        )
    }

    private static func request(for node: ComputedStyleNode, source: ExternalEmbedSource,
                                config: BrowserLayoutConfig) -> BrowserExternalRenderRequest {
        let inherited = node.style.color.map { $0 === config.textColor } ?? true
        let color = components(of: node.style.color ?? config.textColor)
        let fontSize = node.style.fontSize
        var hash: UInt64 = 0xcbf29ce484222325
        let isBlock = node.style.display == .block
        // Everything the picture or what it is read as depends on: a formula is drawn in
        // display style as a block, and a hidden one is read as nothing.
        let seed = "\(source.kind.rawValue)|\(isBlock)|\(fontSize)|\(color.red),\(color.green),\(color.blue),"
            + "\(color.alpha)|\(source.altText ?? "")|\(source.markup)"
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        func length(_ name: String) -> CGFloat? {
            guard var value = node.semanticElement?.attribute(name)?.trimmingCharacters(in: .whitespaces).lowercased()
            else { return nil }
            if value.hasSuffix("px") { value.removeLast(2) }
            guard let number = Double(value), number > 0 else { return nil }
            return CGFloat(number)
        }
        return BrowserExternalRenderRequest(
            sourceKey: BrowserExternalRenderRequest.sourcePrefix + "\(source.kind.rawValue):\(String(hash, radix: 16))",
            kind: source.kind, markup: source.markup, fontSize: fontSize, textColor: color,
            usesThemeTextColor: inherited, isBlock: isBlock,
            altText: source.altText, width: length("width"), height: length("height"))
    }

    private static func components(of color: PlatformColor) -> BrowserExternalRenderRequest.Color {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            color.cgColor.converted(to: $0, intent: .defaultIntent, options: nil)
        }
        let values = srgb?.components ?? color.cgColor.components ?? [0, 0, 0, 1]
        switch values.count {
        case 4...: return .init(red: values[0], green: values[1], blue: values[2], alpha: values[3])
        case 2: return .init(red: values[0], green: values[0], blue: values[0], alpha: values[1])
        default: return .init(red: 0, green: 0, blue: 0, alpha: 1)
        }
    }
}
