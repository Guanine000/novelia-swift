#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The positioned layout the engine does.
///
/// `position: relative` makes a box the containing block of its absolutely
/// positioned children; its own offsets are not applied. `position: absolute`
/// is laid out for the shape books build interface panels from: a label
/// pinned inside the block that holds it, by `top` or `bottom` and `left` or `right`.
///
/// A positioned box is walked and painted where it stands in the document,
/// like every box, so pages keep their text in reading order. One declared
/// before a sibling it overlaps is therefore painted under it, where CSS 2.1
/// Appendix E paints positioned boxes last; `z-index` is parsed and not yet
/// applied.
///
/// `accepts` turns away what that does not cover:
/// - a box whose parent is not positioned (its containing block is further up),
///   or is not a block made of blocks (the box would sit among lines of text);
/// - a box with neither `top` nor `bottom`, or neither `left` nor `right`: its place
///   would be where the flow left it, which the engine does not track for it;
/// - a percentage `top` or `bottom`, which needs the containing block's height;
/// - a box pinned by `bottom` alone that is not the last box shown in its block: pages are
///   walked in the document's order, and the box, placed at the block's end, would turn the
///   page before what comes after it in the document and stands above it on the page.
///
/// In vertical text the box is judged on the canonical axes the layout runs on
/// (`LogicalFlow.style`): its `right` and `left` are the canonical top and bottom, and
/// its `top` and `bottom` the canonical left and right.
///
/// `fixed` and `sticky` are turned away from the declaration itself
/// (`BrowserLayoutCapabilityScanner`).
enum PositionSupport {
    static func accepts(_ root: ComputedStyleNode, writingMode: ReaderWritingMode) -> Bool {
        func visit(_ node: ComputedStyleNode) -> Bool {
            guard !node.style.isHidden else { return true }
            for child in node.children {
                guard case .element(let element) = child else { continue }
                if element.style.isAbsolutelyPositioned, !element.style.isHidden,
                   !canPlace(element, in: node, writingMode: writingMode) { return false }
                if !visit(element) { return false }
            }
            return true
        }
        return visit(root)
    }

    /// `root` with every absolutely positioned box `accepts` turns away laid out where it
    /// stands in the flow (`position: static`), its insets unused: on the page in reading
    /// order, over nothing and never above the page, where CSS would take it out of the flow
    /// against a containing block the engine does not place it in. Admission reports such a
    /// chapter (`UnsupportedFeature.positioned`).
    static func placingUnplaceableInFlow(_ root: ComputedStyleNode, writingMode: ReaderWritingMode) -> ComputedStyleNode {
        guard !accepts(root, writingMode: writingMode) else { return root }
        func rebuilt(_ node: ComputedStyleNode, style: ComputedStyle) -> ComputedStyleNode {
            // Its children are judged against the box as it is laid out: one turned static is
            // the containing block of nothing, so a box pinned in it goes in the flow too.
            let laidOut = ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                                            children: node.children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                                            anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
            let children = node.children.map { child -> StyleTreeChild in
                guard case .element(let element) = child else { return child }
                var childStyle = element.style
                if childStyle.isAbsolutelyPositioned, !childStyle.isHidden,
                   !canPlace(element, in: laidOut, writingMode: writingMode) {
                    childStyle.position = .static
                }
                return .element(rebuilt(element, style: childStyle))
            }
            return ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                                     children: children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                                     anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
        }
        return rebuilt(root, style: root.style)
    }

    private static func canPlace(_ element: ComputedStyleNode, in parent: ComputedStyleNode,
                                 writingMode: ReaderWritingMode) -> Bool {
        let style = LogicalFlow.style(element.style, mode: writingMode)
        guard element.style.display == .block,
              parent.style.display == .block,
              parent.style.position == .relative || parent.style.position == .absolute,
              style.insetTop != nil || style.insetBottom != nil,
              style.insetLeft != nil || style.insetRight != nil
        else { return false }
        // A percentage of the containing block's height, which layout knows only after.
        for inset in [style.insetTop, style.insetBottom] where inset?.containsPercentage == true {
            return false
        }
        if style.insetTop == nil {
            let index = parent.children.firstIndex { child in
                if case .element(let node) = child { return node === element }
                return false
            } ?? parent.children.endIndex
            let laterShown = parent.children[index...].dropFirst().contains { child in
                guard case .element(let sibling) = child else { return false }
                return !sibling.style.isHidden
            }
            if laterShown { return false }
        }
        // The parent holds blocks only, so nothing of it is a line of text.
        return parent.children.allSatisfy { child in
            switch child {
            case .text(let text): return text.allSatisfy(\.isWhitespace)
            case .element(let sibling):
                return sibling.style.isHidden || sibling.style.display == .block || sibling.style.display == .table
            }
        }
    }
}
