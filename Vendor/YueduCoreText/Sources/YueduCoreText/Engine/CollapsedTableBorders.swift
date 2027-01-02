import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// The collapsing border model (CSS 2.1 §17.6.2), for a table whose
/// `border-collapse` is `collapse`.
///
/// Every edge of the cell grid has one border: the winner among the borders of
/// the boxes that meet there — the two cells, their rows, their row groups and,
/// on the table's outside, the table. The border is centred on the grid line,
/// so each cell holds half of it for layout. `resolve` picks the winners and
/// writes them onto the boxes:
/// - a cell's style gets half of each of its four edges as its border widths;
/// - a cell's `collapsedBorders` names the edges it paints, whole: its top and
///   left, and its bottom and right where no cell lies beyond them. Every edge
///   is painted once, by one cell;
/// - the table, rows and row groups paint no border; the table's own border
///   widths become half of the widest edge along each of its sides, as §17.6.2
///   sizes the table, and it has no padding.
///
/// Cells are found by the slots of the table's grid they cover, so a cell
/// spanning rows meets every cell beside it and the one past its last row.
enum CollapsedTableBorders {

    /// The four borders a box declares.
    struct Sides: Equatable {
        var top = BorderEdge.zero, right = BorderEdge.zero, bottom = BorderEdge.zero, left = BorderEdge.zero

        init() {}

        init(_ style: ComputedStyle) {
            func edge(_ width: CGFloat, _ borderStyle: BorderStyle, _ color: PlatformColor?) -> BorderEdge {
                BorderEdge(width: width, color: color ?? style.color ?? .black, style: width > 0 ? borderStyle : .none)
            }
            top = edge(style.borderTopWidth, style.borderTopStyle, style.borderTopColor)
            right = edge(style.borderRightWidth, style.borderRightStyle, style.borderRightColor)
            bottom = edge(style.borderBottomWidth, style.borderBottomStyle, style.borderBottomColor)
            left = edge(style.borderLeftWidth, style.borderLeftStyle, style.borderLeftColor)
        }
    }

    /// What a box of a collapsed table paints for borders.
    struct Painted: Equatable {
        var top = BorderEdge.zero, right = BorderEdge.zero, bottom = BorderEdge.zero, left = BorderEdge.zero
    }

    /// Where a border comes from. Between borders of one width and style, the
    /// one from the more specific box wins (§17.6.2.1).
    private enum Origin: Int { case table, rowGroup, row, cell }

    private struct Candidate {
        let edge: BorderEdge
        let origin: Origin
    }

    /// §17.6.2.1: a wider border wins; then the more prominent style; then the
    /// box closer to the content; then the one listed first, which callers make
    /// the one further up or to the left.
    private static func winner(_ candidates: [Candidate]) -> BorderEdge {
        func prominence(_ style: BorderStyle) -> Int {
            switch style {
            case .none: return 0
            case .inset: return 1
            case .outset: return 2
            case .dotted: return 3
            case .dashed: return 4
            case .solid: return 5
            }
        }
        var best: Candidate?
        for candidate in candidates where candidate.edge.isVisible {
            guard let current = best else { best = candidate; continue }
            let lhs = (candidate.edge.width, prominence(candidate.edge.style), candidate.origin.rawValue)
            let rhs = (current.edge.width, prominence(current.edge.style), current.origin.rawValue)
            if lhs > rhs { best = candidate }
        }
        return best?.edge ?? .zero
    }

    private struct Cell {
        let box: BlockBox
        let sides: Sides
        let columns: Range<Int>
        let rows: Range<Int>
    }

    private struct Row {
        let box: BlockBox
        let group: BlockBox?
        let isFirstInGroup: Bool
        let isLastInGroup: Bool
    }

    /// Resolves every edge of the grid in `groups` (the table's row groups and
    /// bare rows, in layout order, their cells placed by
    /// `BoxTreeBuilder.assignTableGrid`) and returns the table's style for layout.
    static func resolve(table: ComputedStyle, groups: [BlockBox], columnCount: Int) -> ComputedStyle {
        var rows: [Row] = []
        var cells: [Cell] = []
        for group in groups {
            let bare = group.style.display == .tableRow
            let members = bare ? [group] : group.children
            for (index, row) in members.enumerated() {
                let rowIndex = rows.count
                for cell in row.children {
                    let first = cell.tableColumnIndex
                    cells.append(Cell(box: cell, sides: Sides(cell.style),
                                      columns: first..<(first + max(1, cell.tableColspan)),
                                      rows: rowIndex..<(rowIndex + max(1, cell.tableRowspan))))
                }
                rows.append(Row(box: row, group: bare ? nil : group, isFirstInGroup: index == 0,
                                isLastInGroup: index == members.count - 1))
            }
        }
        // The cells in each row, by their columns: as many entries as cells
        // and rows they span, never the grid's rows × columns, which colspan
        // can make a hundred thousand wide.
        let width = max(columnCount, cells.map(\.columns.upperBound).max() ?? 0)
        var lanes = [[(columns: Range<Int>, cell: Int)]](repeating: [], count: rows.count)
        for (index, cell) in cells.enumerated() {
            for row in cell.rows where row < rows.count { lanes[row].append((cell.columns, index)) }
        }
        // Each row's cells from the left, with the furthest any of them reaches
        // so far: a search from the right stops where nothing reaches back.
        var reach = [[Int]](repeating: [], count: rows.count)
        for row in lanes.indices {
            lanes[row].sort { ($0.columns.lowerBound, $0.cell) < ($1.columns.lowerBound, $1.cell) }
            var furthest = Int.min
            reach[row] = lanes[row].map { furthest = max(furthest, $0.columns.upperBound); return furthest }
        }
        /// The cells reaching into `rows` × `columns`, top to bottom, left to
        /// right. Cells overlap only in a table HTML calls an error, where one
        /// is listed beside the cell over it too.
        func occupants(rows rowRange: Range<Int>, columns: Range<Int>) -> [Cell] {
            var found: [Int] = [], seen = Set<Int>()
            for row in rowRange where row >= 0 && row < rows.count {
                let lane = lanes[row]
                // The first cell starting at or after the range's end.
                var low = 0, high = lane.count
                while low < high {
                    let middle = (low + high) / 2
                    if lane[middle].columns.lowerBound < columns.upperBound { low = middle + 1 } else { high = middle }
                }
                var inRow: [Int] = []
                var index = low - 1
                while index >= 0, reach[row][index] > columns.lowerBound {
                    if lane[index].columns.upperBound > columns.lowerBound { inRow.append(lane[index].cell) }
                    index -= 1
                }
                for cell in inRow.reversed() where seen.insert(cell).inserted { found.append(cell) }
            }
            return found.map { cells[$0] }
        }

        let tableSides = Sides(table)
        var outer = (top: CGFloat(0), right: CGFloat(0), bottom: CGFloat(0), left: CGFloat(0))
        func own(_ box: BlockBox?) -> Sides { box?.tableOwnBorders ?? Sides() }

        for cell in cells {
            let firstRow = rows[cell.rows.lowerBound]
            let lastRowIndex = min(cell.rows.upperBound, rows.count) - 1
            let lastRow = rows[lastRowIndex]
            let above = cell.rows.lowerBound > 0 ? rows[cell.rows.lowerBound - 1] : nil
            let below = lastRowIndex + 1 < rows.count ? rows[lastRowIndex + 1] : nil
            let upper = occupants(rows: (cell.rows.lowerBound - 1)..<cell.rows.lowerBound, columns: cell.columns)
            let lower = occupants(rows: (lastRowIndex + 1)..<(lastRowIndex + 2), columns: cell.columns)
            let before = occupants(rows: cell.rows, columns: (cell.columns.lowerBound - 1)..<cell.columns.lowerBound)
            let after = occupants(rows: cell.rows, columns: cell.columns.upperBound..<(cell.columns.upperBound + 1))
            let isFirst = cell.columns.lowerBound == 0, isLast = cell.columns.upperBound >= width

            // Top: what is above first, so it wins a tie.
            var top: [Candidate] = upper.map { Candidate(edge: $0.sides.bottom, origin: .cell) }
            top.append(Candidate(edge: cell.sides.top, origin: .cell))
            if let above {
                top.append(Candidate(edge: own(above.box).bottom, origin: .row))
                if above.isLastInGroup { top.append(Candidate(edge: own(above.group).bottom, origin: .rowGroup)) }
            }
            top.append(Candidate(edge: own(firstRow.box).top, origin: .row))
            if firstRow.isFirstInGroup { top.append(Candidate(edge: own(firstRow.group).top, origin: .rowGroup)) }
            if above == nil { top.append(Candidate(edge: tableSides.top, origin: .table)) }

            var bottom: [Candidate] = [Candidate(edge: cell.sides.bottom, origin: .cell)]
            bottom += lower.map { Candidate(edge: $0.sides.top, origin: .cell) }
            bottom.append(Candidate(edge: own(lastRow.box).bottom, origin: .row))
            if lastRow.isLastInGroup { bottom.append(Candidate(edge: own(lastRow.group).bottom, origin: .rowGroup)) }
            if let below {
                bottom.append(Candidate(edge: own(below.box).top, origin: .row))
                if below.isFirstInGroup { bottom.append(Candidate(edge: own(below.group).top, origin: .rowGroup)) }
            } else {
                bottom.append(Candidate(edge: tableSides.bottom, origin: .table))
            }

            var left: [Candidate] = before.map { Candidate(edge: $0.sides.right, origin: .cell) }
            left.append(Candidate(edge: cell.sides.left, origin: .cell))
            if isFirst {
                left.append(Candidate(edge: own(firstRow.box).left, origin: .row))
                left.append(Candidate(edge: own(firstRow.group).left, origin: .rowGroup))
                left.append(Candidate(edge: tableSides.left, origin: .table))
            }

            var right: [Candidate] = [Candidate(edge: cell.sides.right, origin: .cell)]
            right += after.map { Candidate(edge: $0.sides.left, origin: .cell) }
            // The table's side only at the grid's last column (WebKit
            // `RenderTableCell::computeCollapsedEndBorder`).
            if isLast {
                right.append(Candidate(edge: own(firstRow.box).right, origin: .row))
                right.append(Candidate(edge: own(firstRow.group).right, origin: .rowGroup))
                right.append(Candidate(edge: tableSides.right, origin: .table))
            }

            let edges = Sides.resolved(top: winner(top), right: winner(right), bottom: winner(bottom), left: winner(left))
            // An edge with no cell beyond it is painted by this one.
            apply(edges, to: cell.box, paintsBottom: lower.isEmpty, paintsRight: after.isEmpty)
            if above == nil { outer.top = max(outer.top, edges.top.width) }
            if below == nil { outer.bottom = max(outer.bottom, edges.bottom.width) }
            if isFirst { outer.left = max(outer.left, edges.left.width) }
            if isLast { outer.right = max(outer.right, edges.right.width) }
        }

        var style = table
        style.borderTopWidth = outer.top / 2
        style.borderRightWidth = outer.right / 2
        style.borderBottomWidth = outer.bottom / 2
        style.borderLeftWidth = outer.left / 2
        style.paddingTop = .px(0); style.paddingRight = .px(0)
        style.paddingBottom = .px(0); style.paddingLeft = .px(0)
        // Cells are set edge to edge: the model has no border-spacing.
        style.borderSpacingHorizontal = .px(0)
        style.borderSpacingVertical = .px(0)
        return style
    }

    private static func apply(_ edges: Sides, to cell: BlockBox, paintsBottom: Bool, paintsRight: Bool) {
        cell.style.borderTopWidth = edges.top.width / 2
        cell.style.borderRightWidth = edges.right.width / 2
        cell.style.borderBottomWidth = edges.bottom.width / 2
        cell.style.borderLeftWidth = edges.left.width / 2
        func centred(_ edge: BorderEdge) -> BorderEdge {
            var edge = edge
            edge.isCentredOnEdge = true
            return edge
        }
        cell.collapsedBorders = Painted(
            top: centred(edges.top),
            right: paintsRight ? centred(edges.right) : .zero,
            bottom: paintsBottom ? centred(edges.bottom) : .zero,
            left: centred(edges.left))
    }
}

private extension CollapsedTableBorders.Sides {
    static func resolved(top: BorderEdge, right: BorderEdge, bottom: BorderEdge, left: BorderEdge) -> Self {
        var sides = Self()
        sides.top = top; sides.right = right; sides.bottom = bottom; sides.left = left
        return sides
    }
}
