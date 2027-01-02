import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// What sized a table column (`TableLayout.distribute`).
enum TableColumnKind: Equatable {
    /// Its cells' content.
    case auto
    /// A length `width` on a cell or a column element.
    case fixed
    /// A percentage `width` (0…1), of the table's width less its border
    /// spacing (WebKit `AutoTableLayout`).
    case percent(CGFloat)
}

/// A column's column element and the group around it (CSS 2.1 §17.3). They
/// take no room and draw no text; their widths size the column and their
/// backgrounds paint under its cells.
struct TableColumnStyle {
    var column: ComputedStyle?
    var group: ComputedStyle?

    /// The column element's `width`, else its group's.
    var width: CSSLength? {
        for style in [column, group] {
            guard let style else { continue }
            if case .auto = style.width { continue }
            return style.width
        }
        return nil
    }
}

/// A table's column elements in order, each kept once with the columns it
/// covers: `span="1000"` on two thousand of them is two thousand entries, not
/// two million copies of a style.
/// How wide a table with captions and its wrapper are (CSS 2.1 §17.4): the
/// table's `width` (an auto width is its columns' preferred width, at most
/// what the containing block leaves), then `max-width`, then at least its
/// captions' narrowest, then `min-width` (WebKit `RenderTable::
/// updateLogicalWidth` and `computePreferredLogicalWidths`). Lengths are of
/// the containing block, decided where the wrapper is laid out: a percentage
/// table in a padded block is a share of what the padding leaves.
struct TableWrapperSizing {
    var width: CSSLength
    var minWidth: CSSLength?
    var maxWidth: CSSLength?
    /// The widest caption's narrowest border box.
    var narrowest: CGFloat

    /// The table box's `width` as it is to be laid out (its own box-sizing)
    /// and the wrapper's content width.
    func widths(table: ComputedStyle, preferred: CGFloat?, wrapperMargins: CGFloat, containerWidth: CGFloat,
                rootFontSize: CGFloat, viewportWidth: CGFloat? = nil, viewportHeight: CGFloat? = nil)
        -> (table: CGFloat, wrapper: CGFloat)?
    {
        func resolve(_ length: CSSLength?) -> CGFloat? {
            length.flatMap {
                CSSLengthResolver.resolve($0, emBase: table.fontSize, remBase: rootFontSize, percentBase: containerWidth,
                                          viewportHeight: viewportHeight, viewportWidth: viewportWidth)
            }
        }
        let chrome = (resolve(table.paddingLeft) ?? 0) + (resolve(table.paddingRight) ?? 0)
            + table.borderLeftWidth + table.borderRightWidth
        // What a declared length measures beyond the content box.
        let declaredExtras = table.boxSizingBorderBox ? chrome : 0
        var content: CGFloat
        if let declared = resolve(width) {
            content = declared - declaredExtras
        } else if let preferred {
            content = min(preferred, max(0, containerWidth - wrapperMargins - chrome))
        } else {
            return nil
        }
        if let most = resolve(maxWidth) { content = min(content, most - declaredExtras) }
        content = max(content, narrowest - chrome)
        if let least = resolve(minWidth) { content = max(content, least - declaredExtras) }
        content = max(0, content)
        return (content + declaredExtras, content + chrome)
    }
}

struct TableColumnStyles {
    /// Each element's style and the column after its last.
    private var runs: [(style: TableColumnStyle, end: Int)] = []

    /// How many columns the elements cover.
    var count: Int { runs.last?.end ?? 0 }

    mutating func append(_ style: TableColumnStyle, columns: Int) {
        guard columns > 0 else { return }
        runs.append((style, count + columns))
    }

    /// The style of `column`, nil past the last element.
    func style(at column: Int) -> TableColumnStyle? {
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if runs[middle].end <= column { low = middle + 1 } else { high = middle }
        }
        return column >= 0 && low < runs.count ? runs[low].style : nil
    }

    /// Each element's style with the columns it covers below `limit`.
    func ranges(below limit: Int) -> [(columns: Range<Int>, style: TableColumnStyle)] {
        var start = 0, result: [(columns: Range<Int>, style: TableColumnStyle)] = []
        for run in runs {
            guard start < limit else { break }
            result.append((start..<min(run.end, limit), run.style))
            start = run.end
        }
        return result
    }
}

/// A cell as `TableLayout` places it: its rows, from its first, and its
/// columns' extent.
private struct PlacedCell {
    let box: BlockBox
    let row: Int
    let rows: Int
    let x: CGFloat
    let width: CGFloat
    let contentHeight: CGFloat
    /// Its border box's height: its content's, or its own `height`'s.
    let needed: CGFloat
    /// Aligned on its row's baseline: where its own first line's baseline is,
    /// from its border-box top (`RenderTableCell::cellBaselinePosition`). nil
    /// for a cell aligned otherwise, or one with no content below its top edge.
    let baseline: CGFloat?
    var lastRow: Int { row + rows - 1 }
}

/// Automatic table layout for the separated-borders model (CSS 2.1 §17.5).
///
/// Column max-content widths are measured by BoxTreeBuilder (it owns the font
/// resolver); this stage distributes the table's final content width into the
/// columns, lays each cell out as an ordinary block container at its column
/// width, sizes rows to their tallest cell, and aligns cell content with the
/// row's `vertical-align` chain (cell → row → row group, defaulting to the
/// row's UA `middle`).
///
/// Rows and cells are ordinary block children, so pagination splits between
/// them through the normal PageWalker flow.
enum TableLayout {

    @discardableResult
    static func layOut(
        table box: BlockBox,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        textWritingMode: ReaderWritingMode,
        sourceText: String = "",
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil,
        cjkTypographyStyle: CJKTypographyStyle? = nil,
        fragmentHeight: CGFloat? = nil,
        viewportHeight: CGFloat? = nil,
        viewportWidth: CGFloat? = nil,
        viewport: BrowserViewportLayoutState? = nil
    ) -> CGFloat {
        if box.isTableWrapper {
            return layOutWrapper(
                box, containerWidth: containerWidth, rootFontSize: rootFontSize, textWritingMode: textWritingMode,
                sourceText: sourceText,
                fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle, fragmentHeight: fragmentHeight,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport)
        }
        let sides = BlockLayout.resolveSides(
            box, containerWidth: containerWidth, rootFontSize: rootFontSize, writingMode: .horizontal,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth
        )
        box.margins = sides.margins
        box.padding = sides.padding
        box.borders = sides.borders
        box.contentSize.width = sides.contentWidth
        box.frame = ParentLocalRect(rawValue: CGRect(x: 0, y: 0, width: sides.borderBoxWidth, height: 0))

        let rows = flattenedRows(of: box)
        let bases = box.tableColumnMaxContent ?? []
        guard !rows.isEmpty, !bases.isEmpty else {
            box.contentSize.height = 0
            box.frame = ParentLocalRect(
                rawValue: CGRect(
                    x: 0, y: 0, width: sides.borderBoxWidth,
                    height: box.borders.vertical + box.padding.vertical
                ))
            return 0
        }

        let spacing = borderSpacing(of: box.style, rootFontSize: rootFontSize,
                                    viewportWidth: viewportWidth, viewportHeight: viewportHeight)
        let columns = distribute(
            bases: bases, kinds: box.tableColumnKinds,
            spacingH: spacing.horizontal, contentWidth: box.contentSize.width
        )

        // Every row in order, and whether it is a bare row (its own group).
        var rowList: [(row: BlockBox, group: BlockBox, isBare: Bool)] = []
        for group in box.children {
            let isBare = group.style.display == .tableRow
            for row in isBare ? [group] : group.children { rowList.append((row, group, isBare)) }
        }
        func resolvedHeight(_ style: ComputedStyle) -> CGFloat {
            CSSLengthResolver.resolve(
                style.height, emBase: style.fontSize, remBase: rootFontSize, percentBase: 0,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth
            ) ?? 0
        }

        // Each cell laid out at its columns' width (its first column from the
        // table's grid, `BoxTreeBuilder.assignTableGrid`). Cell and row heights
        // are minima (CSS 2.1 §17.5.3): a row is as tall as its own height and
        // the cells in it that span no rows.
        var placed: [PlacedCell] = []
        var heights = [CGFloat](repeating: 0, count: rowList.count)
        // Per row: the baseline its baseline-aligned cells share, from its top,
        // and the most any of them that spans no rows reaches below it
        // (CSS 2.1 §17.5.3; `RenderTableSection::calcRowLogicalHeight`).
        var baselines = [CGFloat](repeating: 0, count: rowList.count)
        var descents = [CGFloat](repeating: 0, count: rowList.count)
        for (rowIndex, entry) in rowList.enumerated() {
            heights[rowIndex] = resolvedHeight(entry.row.style)
            for cell in entry.row.children {
                let column = min(cell.tableColumnIndex, columns.count)
                let span = min(max(cell.tableColspan, 1), columns.count - column)
                guard span > 0 else { continue }
                let x = spacing.horizontal * CGFloat(column + 1) + columns[..<column].reduce(0, +)
                let width = columns[column..<(column + span)].reduce(0, +) + spacing.horizontal * CGFloat(span - 1)
                // A cell is as wide as its columns. Its own `width` has sized
                // the column (BoxTreeBuilder measured it); applied again
                // inside the column, `width: 25%` would be a quarter of
                // the column.
                cell.style.width = .auto
                // Laid out as tall as its content: its own height is a minimum for
                // its rows, and what it holds is aligned in what they give it.
                let ownHeight = cell.style.height
                let specifiedHeight = resolvedHeight(cell.style)
                cell.style.height = .auto
                let measuresWhole = beginMeasuringWhole(cell, in: viewport)
                let contentHeight = BlockLayout.layOut(
                    root: cell,
                    containerWidth: width,
                    rootFontSize: rootFontSize,
                    writingMode: .horizontal,
                    textWritingMode: textWritingMode,
                    floatContext: nil,
                    sourceText: sourceText,
                    fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                )
                if measuresWhole { viewport?.forceComplete = false }
                cell.style.height = ownHeight
                cell.tableUnderlays = underlays(at: column, of: box)
                    + (entry.isBare ? [] : entry.group.tablePartBackground) + entry.row.tablePartBackground
                let chrome = cell.borders.vertical + cell.padding.vertical
                let rows = min(max(cell.tableRowspan, 1), rowList.count - rowIndex)
                // `height` is the border box's under `box-sizing: border-box`.
                let needed = max(chrome + contentHeight,
                                 cell.style.boxSizingBorderBox ? specifiedHeight : chrome + specifiedHeight)
                var baseline: CGFloat?
                if alignment(of: cell) == .baseline {
                    let top = cell.borders.top + cell.padding.top
                    let own = cell.firstLineBaseline ?? top + contentHeight
                    if own > top + 0.001 { baseline = own }
                }
                placed.append(PlacedCell(box: cell, row: rowIndex, rows: rows, x: x, width: width,
                                         contentHeight: contentHeight, needed: needed, baseline: baseline))
                if rows == 1 { heights[rowIndex] = max(heights[rowIndex], needed) }
                if let baseline {
                    baselines[rowIndex] = max(baselines[rowIndex], baseline)
                    if rows == 1 { descents[rowIndex] = max(descents[rowIndex], needed - baseline) }
                    heights[rowIndex] = max(heights[rowIndex], baselines[rowIndex] + descents[rowIndex])
                }
            }
        }
        // A cell taller than the rows it spans makes the last of them taller, as
        // WebKit lays it out (`RenderTableSection::calcRowLogicalHeight`, its FIXME
        // for webkit.org/b/52185): S025 chapter 3, a 126pt cell over rows of 31.5,
        // 36 and 31.5, leaves the first two and makes the third 54.5. Taken in the
        // order their last rows come, so the rows above each are settled.
        for cell in placed.filter({ $0.rows > 1 }).sorted(by: { $0.lastRow < $1.lastRow }) {
            let above = heights[cell.row..<cell.lastRow].reduce(0, +) + spacing.vertical * CGFloat(cell.rows - 1)
            heights[cell.lastRow] = max(heights[cell.lastRow], cell.needed - above)
        }

        // Each cell aligned once in its rows' final height.
        for cell in placed {
            let height = heights[cell.row...cell.lastRow].reduce(0, +) + spacing.vertical * CGFloat(cell.rows - 1)
            let area = max(0, height - cell.box.borders.vertical - cell.box.padding.vertical)
            let slack = area - cell.contentHeight
            let shift: CGFloat
            switch alignment(of: cell.box) {
            case .middle: shift = max(0, slack / 2)
            case .bottom: shift = max(0, slack)
            case .baseline: shift = cell.baseline.map { max(0, baselines[cell.row] - $0) } ?? 0
            default: shift = 0
            }
            if shift > 0.001 {
                // Laid out again with the shift as padding, which is put back after:
                // laid out again later (inside a float, say), the cell is aligned
                // from its own padding, not from one already shifted.
                let ownPadding = cell.box.style.paddingTop, ownHeight = cell.box.style.height
                cell.box.style.paddingTop = .px(cell.box.padding.top + shift)
                cell.box.style.height = .auto
                defer { cell.box.style.paddingTop = ownPadding; cell.box.style.height = ownHeight }
                BlockLayout.layOut(
                    root: cell.box,
                    containerWidth: cell.width,
                    rootFontSize: rootFontSize,
                    writingMode: .horizontal,
                    textWritingMode: textWritingMode,
                    floatContext: nil,
                    sourceText: sourceText,
                    fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport
                )
            }
            cell.box.contentSize.height = area
            cell.box.logicalInlineOrigin = cell.x
            cell.box.logicalBlockOrigin = 0
            // A cell spanning rows is its first row's child and reaches below it.
            cell.box.frame = ParentLocalRect(
                rawValue: CGRect(
                    x: cell.x, y: 0, width: cell.width, height: height
                ))
        }

        // Rows tied together by cells spanning them: paging moves them as one.
        var lastTied = Array(rowList.indices)
        for cell in placed { lastTied[cell.row] = max(lastTied[cell.row], cell.lastRow) }
        var bandStart = 0
        while bandStart < rowList.count {
            var bandEnd = lastTied[bandStart], next = bandStart
            while next < bandEnd { next += 1; bandEnd = max(bandEnd, lastTied[next]) }
            let first = rowList[bandStart].row
            first.tableBandRows = bandEnd - bandStart + 1
            first.tableBandHeight = heights[bandStart...bandEnd].reduce(0, +)
                + spacing.vertical * CGFloat(bandEnd - bandStart)
            for inside in (bandStart + 1)..<(bandEnd + 1) { rowList[inside].row.tableBandRows = 1 }
            bandStart = bandEnd + 1
        }

        var cursorY = spacing.vertical
        var rowIndex = 0
        for group in box.children {
            let isBareRow = group.style.display == .tableRow
            let groupRows = isBareRow ? [group] : group.children
            var localY: CGFloat = 0
            for row in groupRows {
                let rowHeight = heights[rowIndex]
                rowIndex += 1
                // Row frames are relative to their GROUP's content box; a bare
                // row's group IS the table's content box.
                let rowY = isBareRow ? cursorY : localY
                row.contentSize = CGSize(width: box.contentSize.width, height: rowHeight)
                row.logicalInlineOrigin = 0
                row.logicalBlockOrigin = rowY
                row.frame = ParentLocalRect(
                    rawValue: CGRect(
                        x: 0, y: rowY, width: box.contentSize.width, height: rowHeight
                    ))
                localY += rowHeight + spacing.vertical
            }

            // Group frames span their rows so a styled group background paints
            // over the whole band. Bare rows carry their own background.
            let groupHeight = max(0, localY - spacing.vertical)
            if !isBareRow {
                group.contentSize = CGSize(width: box.contentSize.width, height: groupHeight)
                group.logicalInlineOrigin = 0
                group.logicalBlockOrigin = cursorY
                group.frame = ParentLocalRect(
                    rawValue: CGRect(
                        x: 0, y: cursorY, width: box.contentSize.width, height: groupHeight
                    ))
            }
            cursorY += groupHeight + spacing.vertical
        }

        box.tableFirstRowBaseline = firstRowBaseline(of: box, rows: rowList, placed: placed)
        box.contentSize.height = max(0, cursorY)
        if let used = CSSLengthResolver.resolve(
            box.style.height, emBase: box.style.fontSize, remBase: rootFontSize, percentBase: 0,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth
        ) {
            box.contentSize.height = max(box.contentSize.height, used)
        }
        box.frame = ParentLocalRect(
            rawValue: CGRect(
                x: 0, y: 0, width: sides.borderBoxWidth,
                height: box.borders.vertical + box.padding.vertical + box.contentSize.height
            ))
        return box.contentSize.height
    }

    /// The first row's baseline from the table's border-box top (WebKit
    /// `RenderTableSection::firstLineBaseline`): the lowest first-line
    /// baseline of its cells aligned on the baseline; with none, the lowest
    /// bottom of its cells' content; nil when no cell in it has content.
    /// Scroll mode shapes only the lines in view (`BrowserViewportLayoutState.lines`),
    /// whose first may be any line of a cell, or none. A cell aligned on the
    /// baseline is placed by its first line, so it is measured whole: every
    /// line, as paged layout measures it. Its second pass, shifted, is not.
    /// True when this turned whole measuring on, for the caller to turn off.
    @inline(never)
    private static func beginMeasuringWhole(_ cell: BlockBox, in viewport: BrowserViewportLayoutState?) -> Bool {
        guard let viewport, !viewport.forceComplete, alignment(of: cell) == .baseline else { return false }
        viewport.forceComplete = true
        return true
    }

    private static func firstRowBaseline(
        of table: BlockBox, rows: [(row: BlockBox, group: BlockBox, isBare: Bool)], placed: [PlacedCell]
    ) -> CGFloat? {
        guard let first = rows.first else { return nil }
        let rowTop = table.borders.top + table.padding.top + first.row.frame.minY
            + (first.isBare ? 0 : first.group.frame.minY)
        let cells = placed.filter { $0.row == 0 }
        let aligned = cells.filter { $0.baseline != nil }.compactMap { cell in
            cell.box.firstLineBaseline.map { rowTop + cell.box.frame.minY + $0 }
        }
        if let lowest = aligned.max() { return lowest }
        return cells.filter { $0.contentHeight > 0 }
            .map { rowTop + $0.box.frame.minY + $0.box.borders.top + $0.box.padding.top + $0.contentHeight }.max()
    }


    /// Rows in paint order: header groups, body groups and bare rows, footer
    /// groups (build-time order is already reordered per CSS 2.1 §17.2.1).
    private static func flattenedRows(of table: BlockBox) -> [BlockBox] {
        var rows: [BlockBox] = []
        for group in table.children {
            if group.style.display == .tableRow {
                rows.append(group)
            } else {
                rows.append(contentsOf: group.children)
            }
        }
        return rows
    }

    /// Grows or shrinks the measured columns into the table's final content
    /// width. A column a `width` sized keeps it while the others take up the
    /// difference, proportionally to their bases. Room left over goes as WebKit
    /// gives it (`AutoTableLayout::layout`): to the columns sized by their
    /// content, else to the ones sized by a length, else to the percentages.
    /// When the sized ones alone do not fit, all of them scale.
    static func distribute(bases: [CGFloat], kinds: [TableColumnKind], spacingH: CGFloat, contentWidth: CGFloat) -> [CGFloat] {
        let available = contentWidth - spacingH * CGFloat(bases.count + 1)
        func kind(_ index: Int) -> TableColumnKind { kinds.indices.contains(index) ? kinds[index] : .auto }
        // A percentage is of the width the table has now.
        let bases = bases.indices.map { index -> CGFloat in
            if case .percent(let fraction) = kind(index) { return max(0, fraction * available) }
            return bases[index]
        }
        let baseSum = bases.reduce(0, +)
        let slack = available - baseSum
        guard abs(slack) > 0.001, baseSum > 0 else { return bases }
        func isPercent(_ index: Int) -> Bool {
            if case .percent = kind(index) { return true }
            return false
        }
        func scaled(_ takers: [Int], into room: CGFloat) -> [CGFloat] {
            let takerSum = takers.reduce(0) { $0 + bases[$1] }
            let scale = room / takerSum
            return bases.indices.map { takers.contains($0) ? bases[$0] * scale : bases[$0] }
        }
        if slack > 0 {
            let order: [(Int) -> Bool] = [{ kind($0) == .auto }, { kind($0) == .fixed }, isPercent]
            for taking in order {
                let takers = bases.indices.filter { taking($0) && bases[$0] > 0 }
                let takerSum = takers.reduce(0) { $0 + bases[$1] }
                if takerSum > 0 { return scaled(takers, into: takerSum + slack) }
            }
        } else {
            let autos = bases.indices.filter { kind($0) == .auto }
            let autoSum = autos.reduce(0) { $0 + bases[$1] }
            let sizedSum = baseSum - autoSum
            if autoSum > 0, autos.count < bases.count, sizedSum < available {
                return scaled(autos, into: available - sizedSum)
            }
        }
        return bases.map { max(0, $0 + slack * $0 / baseSum) }
    }

    /// How wide the columns want to be, spacing aside (WebKit
    /// `AutoTableLayout::computeIntrinsicLogicalWidths`): their content, and wide
    /// enough that a percentage column holding its content is that share of the
    /// table, and that the other columns fit in what the percentages leave.
    static func preferredWidth(bases: [CGFloat], kinds: [TableColumnKind]) -> CGFloat {
        let sum = bases.reduce(0, +)
        var widestPercent: CGFloat = 0, others: CGFloat = 0, remaining: CGFloat = 1
        var hasPercent = false
        let epsilon: CGFloat = 1e-6
        for (index, base) in bases.enumerated() {
            if kinds.indices.contains(index), case .percent(let fraction) = kinds[index] {
                hasPercent = true
                let share = min(max(fraction, 0), remaining)
                widestPercent = max(widestPercent, base / max(share, epsilon))
                remaining -= share
            } else {
                others += base
            }
        }
        guard hasPercent else { return sum }
        // Columns left no room (the percentages reach 100%) make the table as wide
        // as it may be: its container caps it.
        let forOthers = others > 0 ? others / max(remaining, epsilon) : 0
        return max(sum, widestPercent, forOthers)
    }

    /// What paints under a cell in its first column: the column's group, then
    /// the column, where they have a background.
    private static func underlays(at column: Int, of table: BlockBox) -> [ComputedStyle] {
        guard let styles = table.tableColumnStyles.style(at: column) else { return [] }
        return [styles.group, styles.column].compactMap { style in
            guard let style, style.backgroundColor != nil || style.backgroundImage != nil else { return nil }
            return style
        }
    }

    /// The widths of a table with captions and of its wrapper
    /// (`TableWrapperSizing`), in its containing block: set before the block
    /// it is in resolves its margins and places it (`BlockLayout.
    /// resolveBlockReplacedSize`), so an auto margin centres the final width.
    /// Each time from the authored lengths, so setting them again changes
    /// nothing.
    @inline(never)
    static func sizeWrapper(_ wrapper: BlockBox, containerWidth: CGFloat, rootFontSize: CGFloat,
                            viewportWidth: CGFloat?, viewportHeight: CGFloat?) {
        guard let sizing = wrapper.tableWrapperSizing, let table = wrapper.children.first(where: \.styleIsTable) else { return }
        let margins = [wrapper.style.marginLeft, wrapper.style.marginRight].reduce(CGFloat(0)) {
            $0 + (CSSLengthResolver.resolve($1, emBase: wrapper.style.fontSize, remBase: rootFontSize,
                                            percentBase: containerWidth, viewportHeight: viewportHeight,
                                            viewportWidth: viewportWidth) ?? 0)
        }
        guard let widths = sizing.widths(table: table.style, preferred: table.shrinkToFitContentWidth,
                                         wrapperMargins: margins, containerWidth: containerWidth,
                                         rootFontSize: rootFontSize, viewportWidth: viewportWidth,
                                         viewportHeight: viewportHeight) else { return }
        table.style.width = .px(widths.table)
        wrapper.style.width = .px(widths.wrapper)
    }

    /// A table with captions (`BoxTreeBuilder.tableWrapper`): the table box
    /// and the captions stacked in the wrapper, each as wide as it. The
    /// wrapper establishes a block formatting context, so its children's
    /// margins stay inside it and collapse only with each other.
    @inline(never)
    private static func layOutWrapper(
        _ wrapper: BlockBox,
        containerWidth: CGFloat,
        rootFontSize: CGFloat,
        textWritingMode: ReaderWritingMode,
        sourceText: String,
        fontResolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?,
        cjkTypographyStyle: CJKTypographyStyle?,
        fragmentHeight: CGFloat?,
        viewportHeight: CGFloat?,
        viewportWidth: CGFloat?,
        viewport: BrowserViewportLayoutState?
    ) -> CGFloat {
        sizeWrapper(wrapper, containerWidth: containerWidth, rootFontSize: rootFontSize,
                    viewportWidth: viewportWidth, viewportHeight: viewportHeight)
        let sides = BlockLayout.resolveSides(
            wrapper, containerWidth: containerWidth, rootFontSize: rootFontSize, writingMode: .horizontal,
            viewportHeight: viewportHeight, viewportWidth: viewportWidth
        )
        wrapper.margins = sides.margins
        wrapper.padding = sides.padding
        wrapper.borders = sides.borders
        wrapper.contentSize.width = sides.contentWidth
        let width = sides.contentWidth
        var cursor: CGFloat = 0
        var previousMarginBottom: CGFloat?
        for child in wrapper.children {
            let contentHeight: CGFloat
            if child.styleIsTable {
                contentHeight = layOut(
                    table: child, containerWidth: width, rootFontSize: rootFontSize, textWritingMode: textWritingMode,
                    sourceText: sourceText,
                    fontResolver: fontResolver, cjkTypographyStyle: cjkTypographyStyle,
                    fragmentHeight: fragmentHeight, viewportHeight: viewportHeight,
                    viewportWidth: viewportWidth, viewport: viewport)
            } else {
                contentHeight = BlockLayout.layOut(
                    root: child, containerWidth: width, rootFontSize: rootFontSize, writingMode: .horizontal,
                    textWritingMode: textWritingMode, floatContext: nil, sourceText: sourceText, fontResolver: fontResolver,
                    cjkTypographyStyle: cjkTypographyStyle, fragmentHeight: fragmentHeight,
                    viewportHeight: viewportHeight, viewportWidth: viewportWidth, viewport: viewport)
            }
            let top = previousMarginBottom.map { Margins.collapse($0, child.margins.top) - $0 } ?? child.margins.top
            cursor += top
            let height = child.borders.vertical + child.padding.vertical + contentHeight
            child.logicalInlineOrigin = child.margins.left
            child.logicalBlockOrigin = cursor
            child.frame = ParentLocalRect(rawValue: CGRect(
                x: child.margins.left, y: cursor, width: child.borderBoxWidth, height: height))
            cursor += height + child.margins.bottom
            previousMarginBottom = child.margins.bottom
        }
        wrapper.contentSize.height = cursor
        wrapper.frame = ParentLocalRect(rawValue: CGRect(x: 0, y: 0, width: sides.borderBoxWidth, height: cursor))
        return cursor
    }

    /// The cell's own `vertical-align`, which HTML's rows and cells inherit
    /// from their row group (middle) or table (baseline). `super` and `sub`
    /// act as `baseline` on a cell (CSS 2.1 §17.5.3).
    private static func alignment(of cell: BlockBox) -> CSSVerticalAlign {
        switch cell.style.verticalAlign {
        case .top, .middle, .bottom: return cell.style.verticalAlign
        case .baseline, .sup, .sub: return .baseline
        }
    }

    /// Resolved border-spacing; em resolves against the table's own font size.
    /// Percentages are invalid for this property and compute to zero here.
    static func borderSpacing(
        of style: ComputedStyle,
        rootFontSize: CGFloat,
        viewportWidth: CGFloat?,
        viewportHeight: CGFloat?
    ) -> (horizontal: CGFloat, vertical: CGFloat) {
        func resolve(_ length: CSSLength?) -> CGFloat {
            guard let length else { return 0 }
            return CSSLengthResolver.resolve(
                length, emBase: style.fontSize, remBase: rootFontSize, percentBase: 0,
                viewportHeight: viewportHeight, viewportWidth: viewportWidth
            ).map { max(0, $0) } ?? 0
        }
        return (resolve(style.borderSpacingHorizontal), resolve(style.borderSpacingVertical))
    }
}
