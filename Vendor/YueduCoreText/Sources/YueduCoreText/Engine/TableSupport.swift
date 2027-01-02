import Foundation

/// Admission boundary for the table subset (CSS 2.1 §17, separated borders
/// and collapsed borders). Anything BoxTreeBuilder/TableLayout cannot honor
/// exactly keeps the chapter on the webview path. The validator mirrors the
/// structure buildTable consumes: table → (captions | column groups | columns |
/// row groups | rows) → cells, in either writing mode, at most `maximumTableNesting`
/// tables deep, no foster-parented text.
enum TableSupport {

    /// Raw `display` values that compute into the layout.
    static let supportedDisplayValues: Set<String> = [
        "table", "table-row-group", "table-header-group",
        "table-footer-group", "table-row", "table-cell",
        "table-caption", "table-column", "table-column-group",
        // A table on the line when it holds rows or cells of its own
        // (`laysOutAsInlineTable`), else an inline-block around its content.
        "inline-table",
    ]

    static func validate(root: ComputedStyleNode) -> [UnsupportedFeature] {
        // The root is built as a block whatever its display (`BoxTreeBuilder.buildBlock`):
        // as a table it would lay out none of its rows.
        if takesTableRole(root) { return [.table] }
        var rejected = false
        walk(root, insideTable: false, tablesAround: 0, rejected: &rejected)
        return rejected ? [.table] : []
    }

    /// The most tables, one in another's cell or caption, the layout takes:
    /// each level stands on the last with two `BlockLayout.layOut` frames and
    /// a `TableLayout.layOut` frame, 55 KB in an unoptimized build (Xcode 27),
    /// on threads with a 512 KB stack (`NestingStackTests`). A cell aligned in
    /// its row is laid out again, its tables with it, so this also bounds how
    /// many times the innermost table is laid out.
    static let maximumTableNesting = 2

    /// `root` with every table past `maximumTableNesting`, or over the grid budget, laid out as
    /// blocks: the table is one block holding its cells and captions as blocks, in source order;
    /// its row groups and rows, and the anonymous boxes CSS put around stray content, give way to
    /// what they hold, and its columns show nothing. So such a table stands no deeper than the
    /// elements it is written with: layout recurses once a box, on threads with a 512 KB stack
    /// (`NestingStackTests`). A row or row group that is a link's target stays a block, to keep
    /// it. A table in one of those cells counts the tables around it as before. Every character
    /// stays and stays in order; the layout stays within its stack and its time. A root of a
    /// table role is a block, as the box tree builds it, its content wrapped as a block's
    /// (`ComputedStyleTreeBuilder.buildTree`). Admission reports such a chapter
    /// (`UnsupportedFeature.table`).
    static func flatteningTablesPastLimits(_ root: ComputedStyleNode) -> ComputedStyleNode {
        var root = root
        if takesTableRole(root) {
            var style = root.style
            style.display = .block
            style.isInlineTable = false
            root = rebuilt(root, style: style, children: root.children)
        }
        guard exceedsLayoutLimits(root) else { return root }
        return rebuilt(root, style: root.style, children: flowChildren(root.children, tablesAround: 0))
    }

    /// Flow content, a table past the limits in it laid out as blocks.
    @inline(never)
    private static func flowChildren(_ children: [StyleTreeChild], tablesAround: Int) -> [StyleTreeChild] {
        var result: [StyleTreeChild] = []
        for child in children {
            guard case .element(let node) = child, laysOutChildrenAsFlow(node) else {
                result.append(child)
                continue
            }
            let isTable = isLaidOutAsTable(node)
            if isTable, tablesAround >= maximumTableNesting || !withinGridBudget(node) {
                let content = flattenedTableContent(node.children, tablesAround: tablesAround)
                if node.tag.isEmpty {
                    // An anonymous table is no element: what it holds takes its place.
                    result += content
                } else {
                    var style = node.style
                    style.display = .block
                    style.isInlineTable = false
                    result.append(.element(rebuilt(node, style: style, children: content)))
                }
            } else {
                result.append(.element(rebuilt(node, style: node.style, children: flowChildren(
                    node.children, tablesAround: tablesAround + (isTable ? 1 : 0)))))
            }
        }
        return result
    }

    /// What a table laid out as blocks holds, in source order (`flatteningTablesPastLimits`).
    @inline(never)
    private static func flattenedTableContent(_ children: [StyleTreeChild], tablesAround: Int) -> [StyleTreeChild] {
        var result: [StyleTreeChild] = []
        for child in children {
            guard case .element(let node) = child else {
                result.append(child)
                continue
            }
            if isPicture(node) {
                // Not a table part (`flowChildren` keeps it, and the content it falls back to).
                result += flowChildren([child], tablesAround: tablesAround)
                continue
            }
            var style = node.style
            switch node.style.display {
            case .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow:
                let content = flattenedTableContent(node.children, tablesAround: tablesAround)
                guard node.anchorID != nil || node.linkTarget != nil else {
                    result += content
                    continue
                }
                style.display = .block
                result.append(.element(rebuilt(node, style: style, children: content)))
            case .tableCell, .tableCaption:
                let content = flowChildren(node.children, tablesAround: tablesAround)
                guard !node.tag.isEmpty else {
                    result += content
                    continue
                }
                style.display = .block
                result.append(.element(rebuilt(node, style: style, children: content)))
            case .tableColumn, .tableColumnGroup:
                style.display = .none
                result.append(.element(rebuilt(node, style: style, children: node.children)))
            default:
                result += flowChildren([child], tablesAround: tablesAround)
            }
        }
        return result
    }

    private static func rebuilt(_ node: ComputedStyleNode, style: ComputedStyle,
                                children: [StyleTreeChild]) -> ComputedStyleNode {
        ComputedStyleNode(tag: node.tag, semanticElement: node.semanticElement, style: style,
                          children: children, nodeID: node.nodeID, linkTarget: node.linkTarget,
                          anchorID: node.anchorID, listItemOrdinal: node.listItemOrdinal)
    }

    /// Whether a tree holds a table past `maximumTableNesting` or over the grid
    /// budget: the limits that keep layout within its stack and its time. Layout
    /// sets such a table as blocks (`flatteningTablesPastLimits`), in either writing mode.
    static func exceedsLayoutLimits(_ root: ComputedStyleNode) -> Bool {
        func exceeds(_ node: ComputedStyleNode, tablesAround: Int) -> Bool {
            let isTable = isLaidOutAsTable(node)
            if isTable, tablesAround >= maximumTableNesting || !withinGridBudget(node) { return true }
            return laysOutChildrenAsFlow(node) && node.children.contains { child in
                guard case .element(let element) = child else { return false }
                return exceeds(element, tablesAround: tablesAround + (isTable ? 1 : 0))
            }
        }
        return exceeds(root, tablesAround: 0)
    }

    /// Elements the box tree builds as pictures or embeds, never as a table part: given
    /// a table role, one would lose its picture and the U+FFFC it holds in the text.
    private static let pictureTags: Set<String> = [
        "img", "svg", "video", "audio", "iframe", "embed", "object", "canvas", "math",
    ]

    /// Whether the box tree builds `node` as a picture or an embed, whatever its `display`:
    /// it is never a table part, and CSS's anonymous table boxes leave it where it is.
    static func isPicture(_ node: ComputedStyleNode) -> Bool { pictureTags.contains(node.tag) }

    /// Whether the box tree lays out what `node` holds as flow: anything but a picture, and an
    /// `object`, which falls back to its content when its picture is missing. An `svg` or a
    /// `math` draws its own; a `video` shows none of its children.
    private static func laysOutChildrenAsFlow(_ node: ComputedStyleNode) -> Bool {
        !isPicture(node) || node.tag == "object"
    }

    /// Whether the box tree lays `node` out as a table: a `display: table` box, or an
    /// inline-table with parts of its own. A picture of either role is a picture.
    private static func isLaidOutAsTable(_ node: ComputedStyleNode) -> Bool {
        !isPicture(node) && (node.style.display == .table || laysOutAsInlineTable(node))
    }

    /// Whether `display` makes the node a table or a part of one.
    private static func takesTableRole(_ node: ComputedStyleNode) -> Bool {
        switch node.style.display {
        case .table, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow, .tableCell,
             .tableCaption, .tableColumn, .tableColumnGroup:
            return true
        default:
            return laysOutAsInlineTable(node)
        }
    }

    private static func walk(
        _ node: ComputedStyleNode,
        insideTable: Bool,
        tablesAround: Int,
        rejected: inout Bool
    ) {
        guard !rejected else { return }
        if pictureTags.contains(node.tag), takesTableRole(node) {
            rejected = true
            return
        }
        let display = node.style.display

        // An inline-table around plain content is one anonymous cell: a
        // shrink-to-fit box on the line, which is what an inline-block is. One
        // with rows or cells of its own is a table on the line.
        let isTable = display == .table || laysOutAsInlineTable(node)
        if isTable {
            guard !insideTable, tablesAround < maximumTableNesting,
                  withinGridBudget(node) else {
                rejected = true
                return
            }
            for child in node.children {
                if !acceptable(child, roles: [.tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableRow,
                                              .tableCaption, .tableColumnGroup, .tableColumn]) {
                    rejected = true
                    return
                }
            }
        } else if display == .tableRow {
            guard insideTable else {
                rejected = true
                return
            }
            for child in node.children where !acceptable(child, roles: [.tableCell]) {
                rejected = true
                return
            }
        } else if display == .tableRowGroup || display == .tableHeaderGroup || display == .tableFooterGroup {
            guard insideTable else {
                rejected = true
                return
            }
            for child in node.children where !acceptable(child, roles: [.tableRow]) {
                rejected = true
                return
            }
        } else if display == .tableCaption || display == .tableColumn || display == .tableColumnGroup {
            // Only a table's own child takes these roles; anywhere else CSS
            // wraps it in an anonymous table, which the box tree does not build.
            guard insideTable else {
                rejected = true
                return
            }
            // Columns are no boxes: what they hold is never rendered.
            if display != .tableCaption { return }
        } else if display == .tableCell {
            guard insideTable else {
                rejected = true
                return
            }
            // colspan="0", as any value that does not parse to one or more, is 1 in HTML
            // (§4.9.11), as the box tree takes it (`BoxTreeBuilder.tableColspan`).
        }

        // What a cell or a caption holds is flow content again: a table in it
        // is a table of its own, laid out in the cell's width; a row or a cell
        // there would need a table around it.
        let holdsFlow = display == .tableCell || display == .tableCaption
        let inside = holdsFlow ? false : insideTable || isTable
        for child in node.children {
            guard case .element(let element) = child else { continue }
            walk(element, insideTable: inside, tablesAround: tablesAround + (isTable ? 1 : 0),
                 rejected: &rejected)
        }
    }

    /// A table-structure child is either whitespace or an element playing one
    /// of the expected roles. Anything else would be foster-parented by a
    /// browser — text lifted out of the table — which the box tree never does.
    private static func acceptable(_ child: StyleTreeChild, roles: Set<CSSDisplay>) -> Bool {
        switch child {
        case .text(let raw):
            return InlineLayout.collapseText(raw, mode: .normal).allSatisfy { $0 == " " || $0 == "\t" }
        case .element(let element):
            // An element that is not displayed makes no box at all.
            return element.style.display == .none || roles.contains(element.style.display)
        }
    }

    /// The most row slots a table's cells may cover together, each cell as many
    /// as the rows it spans: what the layout keeps per row of cells
    /// (`CollapsedTableBorders`) grows with it. A table of ten thousand rows
    /// and three columns covers thirty thousand.
    static let maximumCoveredRowSlots = 1_000_000
    /// The most columns a table may have: the layout keeps a width and a kind
    /// per column. colspan="1000" on a hundred cells of one row makes this many.
    static let maximumColumns = 100_000

    /// Whether the table's grid is within the budget the layout is sized for.
    /// Counted as `BoxTreeBuilder.assignTableGrid` places the cells: a span is
    /// cut at its row group's end, colspan is 1 to 1000 and rowspan 1 to 65534.
    private static func withinGridBudget(_ table: ComputedStyleNode) -> Bool {
        func elements(_ node: ComputedStyleNode) -> [ComputedStyleNode] {
            node.children.compactMap { if case .element(let element) = $0, element.style.display != .none { return element }; return nil }
        }
        var sections: [[ComputedStyleNode]] = [], bare: [ComputedStyleNode] = []
        for child in elements(table) {
            switch child.style.display {
            case .tableRow: bare.append(child)
            case .tableRowGroup, .tableHeaderGroup, .tableFooterGroup:
                if !bare.isEmpty { sections.append(bare); bare = [] }
                sections.append(elements(child).filter { $0.style.display == .tableRow })
            default: continue
            }
        }
        if !bare.isEmpty { sections.append(bare) }
        var slots = 0
        for rows in sections {
            // The columns a row reaches: its own cells, beside the cells above it
            // that span down into it.
            var reaching: [(across: Int, through: Int)] = []
            for (index, row) in rows.enumerated() {
                reaching.removeAll { $0.through < index }
                var columns = reaching.reduce(0) { $0 + $1.across }
                for cell in elements(row) where cell.style.display == .tableCell {
                    let across = min(max(1, integerAttribute("colspan", of: cell) ?? 1), 1000)
                    let down = min(max(1, integerAttribute("rowspan", of: cell) ?? 1), 65534, rows.count - index)
                    columns += across
                    slots += down
                    if down > 1 { reaching.append((across, index + down - 1)) }
                }
                guard columns <= maximumColumns, slots <= maximumCoveredRowSlots else { return false }
            }
        }
        return true
    }

    /// An `inline-table` holding rows, row groups or columns of its own (cells
    /// standing alone in it get their row from the style tree): laid out as a
    /// table, placed on the line as one box.
    static func laysOutAsInlineTable(_ node: ComputedStyleNode) -> Bool {
        node.style.isInlineTable && node.children.contains {
            // A picture given a table role is content (`isPicture`), as the anonymous table
            // boxes take it (`ComputedStyleTreeBuilder.wrappingStrayTableContent`).
            guard case .element(let child) = $0, !isPicture(child) else { return false }
            switch child.style.display {
            case .tableRow, .tableRowGroup, .tableHeaderGroup, .tableFooterGroup, .tableColumn, .tableColumnGroup,
                 .tableCaption, .tableCell: return true
            default: return false
            }
        }
    }

    private static func integerAttribute(_ name: String, of node: ComputedStyleNode) -> Int? {
        guard let raw = node.semanticElement?.attribute(name) else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }
}
