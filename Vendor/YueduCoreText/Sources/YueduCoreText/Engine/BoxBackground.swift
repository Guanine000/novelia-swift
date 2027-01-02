import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// An element's own `background-image` (CSS Backgrounds 3 §3), carried by the
/// fill that paints its box. The page background (html/body) is not one: it
/// goes to the canvas (`BrowserLayoutDocument.RootBackground`).
///
/// The fill carries the layer from the walk to the display list, so a fill
/// that is replaced once its box ends (`FillFragment.decorationID`) keeps it,
/// and the image is placed against the fill's final rect. The bitmap arrives
/// after the walk: the host loads every source the chapter names
/// (`BrowserChapterEvaluation.backgroundImageSources`) and the page or scroll
/// document is handed out with it (`resolvingImages`).
struct BoxBackgroundLayer {
    var style: BackgroundImageStyle
    /// What an `em` in the layer's size or position measures: the box's font size.
    var emBase: CGFloat
    /// What a `rem` measures: the root font size, known with the bitmap.
    var remBase: CGFloat = 16
    var image: PlatformImage? = nil

    init?(style: ComputedStyle) {
        guard let image = style.backgroundImage else { return nil }
        self.style = image
        emBase = style.fontSize
    }

    /// Where the image goes in a fill: positioned in `paddingBox`
    /// (`background-origin: padding-box`) and clipped to `clip`, the fill's
    /// border box (`background-clip: border-box`), the initial values. A
    /// `fixed` layer is positioned against the page instead, and still drawn
    /// only inside its box. nil when there is no bitmap or nothing to paint.
    func tiling(paddingBox: CGRect, clip: CGRect, page: CGRect) -> BackgroundTiling? {
        guard let image else { return nil }
        let area = style.attachment == .fixed ? page : paddingBox
        return BackgroundImageGeometry.tiling(for: image.size, style: style, area: area,
                                              emBase: emBase, remBase: remBase, clip: clip)
    }

    /// `fragments` with every box background's bitmap looked up in `imageLoader`.
    static func resolvingImages(_ fragments: [Fragment], imageLoader: (String) -> PlatformImage?,
                                remBase: CGFloat) -> [Fragment] {
        guard fragments.contains(where: \.carriesBoxBackground) else { return fragments }
        return fragments.map { fragment in
            switch fragment {
            case .fill(var fill) where fill.backgroundLayer != nil:
                if fill.backgroundLayer?.image == nil, let source = fill.backgroundLayer?.style.source {
                    fill.backgroundLayer?.image = imageLoader(source)
                }
                fill.backgroundLayer?.remBase = remBase
                return .fill(fill)
            case .group(let children):
                return .group(resolvingImages(children, imageLoader: imageLoader, remBase: remBase))
            default:
                return fragment
            }
        }
    }

    static func resolvingImages(_ page: PageFragments, imageLoader: (String) -> PlatformImage?,
                                remBase: CGFloat) -> PageFragments {
        let fragments = resolvingImages(page.fragments, imageLoader: imageLoader, remBase: remBase)
        return PageFragments(index: page.index, pageRect: page.pageRect, fragments: fragments)
    }

    /// Every background source in the style tree under `root`, once each, in
    /// document order. A hidden element's subtree displays nothing and names none.
    /// `rootElement` is the `html` element's style when it has a box or a
    /// background (`CSSFrontendResult.rootElementStyle`): the tree starts at
    /// `body`, and the page draws `html`'s image before `body`'s.
    static func sources(rootElement: [ComputedStyle], in root: ComputedStyleNode) -> [String] {
        var sources: [String] = []
        var seen = Set<String>()
        for style in rootElement {
            if let source = style.backgroundImageSource, seen.insert(source).inserted { sources.append(source) }
        }
        // Iterative: a deeply nested chapter must not cost stack here.
        var pending: [ComputedStyleNode] = [root]
        while let node = pending.popLast() {
            guard !node.style.isHidden else { continue }
            if let source = node.style.backgroundImageSource, seen.insert(source).inserted { sources.append(source) }
            for child in node.children.reversed() {
                if case .element(let element) = child { pending.append(element) }
            }
        }
        return sources
    }
}

private extension Fragment {
    var carriesBoxBackground: Bool {
        switch self {
        case .fill(let fill): return fill.backgroundLayer != nil
        case .group(let children): return children.contains(where: \.carriesBoxBackground)
        default: return false
        }
    }
}
