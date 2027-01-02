import SwiftSoup

/// Bounds how deeply a chapter's markup nests, the way Blink caps its parser's DOM depth.
///
/// HTML tree construction has no depth limit, and markup that never closes an element nests
/// one level deeper per paragraph: `第1段<font>…<br><font>…<br>…` puts paragraph N under N
/// `<font>`s, and an unclosed `<div>` per paragraph does the same with blocks. Every stage
/// after the parse recurses once per level (styling, the box tree, layout, the walks over
/// them, releasing the tree), so the tree is bounded as soon as it is parsed, before anything
/// walks it; `LayoutStack`'s threads hold what is left.
///
/// An element at `maximumDepth` whose subtree goes further is rebuilt flat, in document
/// order: its own leaf content stays its own, and each descendant's run of leaf content
/// (text, `<br>`, `<img>`, any element without element children) is wrapped in a shallow copy
/// of that descendant, its tag and attributes without children. A `<div>` per paragraph stays
/// a block per paragraph, and a picture stays in its element. The tree comes out at most two
/// levels deeper than `maximumDepth`: a copy under the element at the limit, and the leaf
/// content in it. What is lost is style inheritance between the levels past the limit; the
/// deepest chapter of the fidelity corpus nests 10.
///
/// Iterative throughout: a recursive walk here would overflow on exactly the input it is for.
enum HTMLNestingLimit {
    /// Levels below `<body>`.
    static let maximumDepth = 64

    /// Parses `html` and bounds the tree below its `<body>`, or below the document when it has
    /// none (a frameset).
    static func parse(_ html: String) throws -> Document {
        let document = try SwiftSoup.parse(html)
        try limit(body(of: document) ?? document, maxDepth: maximumDepth)
        return document
    }

    /// `<html>`'s `<body>`, found without `Document.body()`, which searches the whole tree
    /// recursively when there is none.
    private static func body(of document: Document) -> Element? {
        for html in document.children().array() where html.tagName() == "html" {
            if let body = html.children().array().first(where: { $0.tagName() == "body" }) {
                return body
            }
        }
        return nil
    }

    /// Rebuilds every subtree of `root` deeper than `maxDepth` flat; returns how many.
    @discardableResult
    static func limit(_ root: Element, maxDepth: Int) throws -> Int {
        var flattened = 0
        var pending: [(element: Element, depth: Int)] = [(root, 0)]
        while let (element, depth) = pending.popLast() {
            let children = element.children().array()
            guard depth < maxDepth else {
                if children.contains(where: hasElementChild) {
                    try flattenSubtree(of: element)
                    flattened += 1
                }
                continue
            }
            for child in children {
                pending.append((child, depth + 1))
            }
        }
        return flattened
    }

    private static func hasElementChild(_ node: Node) -> Bool {
        node.getChildNodes().contains { $0 is Element }
    }

    /// Detaches `element`'s children back to front (each removal leaves the remaining
    /// siblings' indexes valid) and returns them in document order, parentless, so
    /// appending them again costs nothing per child.
    private static func detachChildren(of element: Element) throws -> [Node] {
        let children = element.getChildNodes()
        for child in children.reversed() {
            try child.remove()
        }
        return children
    }

    private static func flattenSubtree(of container: Element) throws {
        var rebuilt: [Node] = []
        var run: [Node] = []
        let containerChildren = try detachChildren(of: container)
        var stack: [(owner: Element, children: [Node], next: Int)] = [(container, containerChildren, 0)]

        func flushRun(into owner: Element) throws {
            guard !run.isEmpty else { return }
            if owner === container {
                rebuilt.append(contentsOf: run)
            } else {
                let segment = owner.getAttributes().map {
                    Element(owner.tag(), owner.getBaseUri(), $0.clone())
                } ?? Element(owner.tag(), owner.getBaseUri())
                for node in run {
                    try segment.appendChild(node)
                }
                rebuilt.append(segment)
            }
            run.removeAll()
        }

        while let top = stack.indices.last {
            let frame = stack[top]
            guard frame.next < frame.children.count else {
                try flushRun(into: frame.owner)
                stack.removeLast()
                continue
            }
            let child = frame.children[frame.next]
            stack[top].next += 1
            if let element = child as? Element, hasElementChild(element) {
                try flushRun(into: frame.owner)
                stack.append((element, try detachChildren(of: element), 0))
            } else {
                run.append(child)
            }
        }

        for node in rebuilt {
            try container.appendChild(node)
        }
    }
}
