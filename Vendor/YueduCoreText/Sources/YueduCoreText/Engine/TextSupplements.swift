import Foundation

/// The chapter's text units (`BrowserTextUnit`) on a built box tree, and the client's text laid
/// out with them (`BrowserLayoutConfig.textSupplements`).
///
/// Only boxes change, as in `ParagraphSegmentation`: an added run stands at an empty source
/// range, so the source text and every offset into it stay as written.
///
/// The walk runs on a test thread's 512 KB stack in unoptimized builds: the recursive walk holds
/// no style, and the work on a box is in `@inline(never)` functions of its own
/// (`NestingStackTests`).
enum TextSupplements {
    /// A unit and the runs that hold it: a floated first letter's, then its paragraph's line;
    /// one box's otherwise.
    struct Unit {
        var parts: [(box: BlockBox, runs: Range<Int>)]
        var range: NSRange
        let tag: String
        let decoration: BrowserHostDecoration?
    }

    /// The units of `root`'s boxes, in document order, and the runs of each box `collect` cut at
    /// its line feeds as they were built, for `apply` to put back where it lays out nothing.
    static func collect(_ root: BlockBox) -> (units: [Unit], cut: [(box: BlockBox, runs: [InlineRun])]) {
        var units: [Unit] = []
        var cut: [(box: BlockBox, runs: [InlineRun])] = []
        var letter: Unit?
        walk(root, tag: "", into: &units, letter: &letter, cut: &cut)
        if let letter { units.append(letter) }
        // The walk takes a box's text before its children: a float written before the text
        // beside it is a child of the text's box, and comes after it.
        let ordered = units.enumerated().sorted {
            ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset)
        }.map(\.element)
        return (ordered, cut)
    }

    static func publicUnits(_ units: [Unit], sourceText: String) -> [BrowserTextUnit] {
        let text = sourceText as NSString
        return units.map {
            BrowserTextUnit(sourceRange: $0.range, text: text.substring(with: $0.range), tag: $0.tag,
                            decoration: $0.decoration)
        }
    }

    private static func walk(_ box: BlockBox, tag: String, into units: inout [Unit], letter: inout Unit?,
                             cut: inout [(box: BlockBox, runs: [InlineRun])]) {
        let tag = box.debugTag.isEmpty || box.debugTag.hasPrefix("::") ? tag : box.debugTag.lowercased()
        // A floated first letter is a child of the box whose text it starts: it comes first.
        let letters = box.inlineRuns.isEmpty ? [] : box.children.filter(isFloatedLetter)
        for child in letters {
            walk(child, tag: tag, into: &units, letter: &letter, cut: &cut)
        }
        if !box.inlineRuns.isEmpty {
            let built = box.inlineRuns
            if splitAtLineFeeds(box) { cut.append((box, built)) }
            unitsOfRuns(box, tag: tag, into: &units, letter: &letter, cut: &cut)
        }
        for child in box.children where !letters.contains(where: { $0 === child }) {
            walk(child, tag: tag, into: &units, letter: &letter, cut: &cut)
        }
    }

    private static func isFloatedLetter(_ box: BlockBox) -> Bool {
        box.debugTag == "::first-letter" && box.isFloated
    }

    /// Cuts each run at every line feed it keeps (`white-space: pre`, `pre-wrap`, `pre-line`),
    /// the feed a run of its own, so a line it ends is a unit of its own, as a `<br>`'s is, and
    /// text laid out in place of the line leaves the feed. The runs shape and lay out as the
    /// run did: the same text in the same style.
    @inline(never)
    private static func splitAtLineFeeds(_ box: BlockBox) -> Bool {
        guard box.inlineRuns.contains(where: keepsInnerLineFeed) else { return false }
        var result: [InlineRun] = []
        for run in box.inlineRuns {
            guard keepsInnerLineFeed(run) else { result.append(run); continue }
            let units = Array(run.text.utf16)
            var start = 0
            for index in units.indices where units[index] == 0x0A {
                if index > start { result.append(piece(of: run, units: units, start..<index)) }
                result.append(piece(of: run, units: units, index..<(index + 1)))
                start = index + 1
            }
            if start < units.count { result.append(piece(of: run, units: units, start..<units.count)) }
        }
        box.inlineRuns = result
        return true
    }

    /// A run of text, one to one with its source, holding a line feed and more.
    private static func keepsInnerLineFeed(_ run: InlineRun) -> Bool {
        guard !run.isHardBreak, !run.isGeneratedText, !run.isAtomicUnit, run.decorationEdge == nil,
              run.zeroWidthLead != .hidden, run.text.utf16.count == run.sourceRange.length,
              run.text.utf16.count > 1 else { return false }
        return run.text.utf16.contains(0x0A)
    }

    private static func piece(of run: InlineRun, units: [UInt16], _ range: Range<Int>) -> InlineRun {
        var piece = InlineRun(text: String(decoding: units[range], as: UTF16.self), style: run.style,
                              sourceRange: NSRange(location: run.sourceRange.location + range.lowerBound,
                                                   length: range.count),
                              nodeID: run.nodeID, linkTarget: run.linkTarget)
        piece.attributedSource = run.attributedSource
        piece.inlineDecorations = run.inlineDecorations
        if range.lowerBound == 0 { piece.zeroWidthLead = run.zeroWidthLead }
        return piece
    }

    /// The units of `box`'s runs: one per line a `<br>` or a kept line feed ends, each from its
    /// first character of text to its last. An inline-block's blocks have units of their own,
    /// between.
    @inline(never)
    private static func unitsOfRuns(_ box: BlockBox, tag: String, into units: inout [Unit], letter: inout Unit?,
                                    cut: inout [(box: BlockBox, runs: [InlineRun])]) {
        let isLetter = isFloatedLetter(box)
        let decoration = box.hostDecoration
        var groupStart = 0
        var start: Int?
        var end = 0
        var hasText = false
        func close(upTo groupEnd: Int) {
            if hasText, let start {
                emit(Unit(parts: [(box, groupStart..<groupEnd)], range: NSRange(location: start, length: end - start),
                          tag: tag, decoration: decoration), isLetter: isLetter, into: &units, letter: &letter)
            }
            groupStart = groupEnd
            start = nil
            end = 0
            hasText = false
        }
        for (index, run) in box.inlineRuns.enumerated() {
            if let inner = run.inlineBlock {
                close(upTo: index)
                walk(inner, tag: tag, into: &units, letter: &letter, cut: &cut)
                groupStart = index + 1
                continue
            }
            if run.isHardBreak {
                close(upTo: index + 1)
                continue
            }
            guard run.sourceRange.length > 0, run.atomic == nil, !run.isGeneratedText else { continue }
            // A line feed the run keeps ends the line, and is no part of it.
            let endsLine = run.text.utf16.last == 0x0A && run.text.utf16.count == run.sourceRange.length
            start = min(start ?? run.sourceRange.location, run.sourceRange.location)
            end = max(end, NSMaxRange(run.sourceRange) - (endsLine ? 1 : 0))
            if run.zeroWidthLead != .hidden,
               run.ruby != nil || run.combined != nil || run.text.contains(where: { !$0.isWhitespace }) {
                hasText = true
            }
            if endsLine { close(upTo: index + 1) }
        }
        close(upTo: box.inlineRuns.count)
    }

    /// Adds `unit`; a floated first letter waits for the text it starts, and is one unit with it.
    private static func emit(_ unit: Unit, isLetter: Bool, into units: inout [Unit], letter: inout Unit?) {
        var unit = unit
        if let pending = letter {
            letter = nil
            if NSMaxRange(pending.range) == unit.range.location, !isLetter {
                unit.parts = pending.parts + unit.parts
                unit.range = NSRange(location: pending.range.location, length: NSMaxRange(unit.range) - pending.range.location)
            } else {
                units.append(pending)
            }
        }
        if isLetter { letter = unit } else { units.append(unit) }
    }

    // MARK: - Laying out the client's text

    /// Asks `config.textSupplements` for the text to lay out with `units`, and lays it out.
    /// `shrinking` are the pieces of split paragraphs that shrink to fit; returned are those
    /// and the blocks added beside them, for `ParagraphSegmentation.measure`.
    static func apply(_ units: [Unit], offered: [BrowserTextUnit], cut: [(box: BlockBox, runs: [InlineRun])],
                      shrinking: [BlockBox], sourceText: String, config: BrowserLayoutConfig) -> [BlockBox] {
        var laidOut = Set<ObjectIdentifier>()
        // A box `collect` cut at its line feeds and nothing is laid out in lays out as built.
        defer {
            for (box, runs) in cut where !laidOut.contains(ObjectIdentifier(box)) { box.inlineRuns = runs }
        }
        guard let supplements = config.textSupplements, !units.isEmpty else { return shrinking }
        var answered: [Int: BrowserTextSupplement] = [:]
        for answer in supplements(offered) where units.indices.contains(answer.unit) {
            guard answered[answer.unit] == nil else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "unit[\(answer.unit)]", property: nil,
                    message: "textSupplements answered a unit twice; the first answer kept"))
                continue
            }
            guard !answer.text.isEmpty else { continue }
            answered[answer.unit] = answer
        }
        guard !answered.isEmpty else { return shrinking }
        // By the box the unit ends in: a box's additions are laid out together. Each unit's look
        // is taken before any is replaced, which changes its box's runs under the others' ranges.
        var cuts: [ObjectIdentifier: (box: BlockBox, cuts: [Cut])] = [:]
        var order: [ObjectIdentifier] = []
        for (index, unit) in units.enumerated() {
            guard let answer = answered[index], let last = unit.parts.last else { continue }
            let key = ObjectIdentifier(last.box)
            if cuts[key] == nil { order.append(key); cuts[key] = (last.box, []) }
            cuts[key]?.cuts.append(Cut(runs: last.runs, unit: unit, supplement: answer, look: look(of: unit)))
        }
        laidOut = Set(order)
        var result = shrinking
        for key in order {
            guard let entry = cuts[key] else { continue }
            let ends = replace(in: entry.box, cuts: entry.cuts, sourceText: sourceText as NSString, config: config)
            let after = zip(entry.cuts, ends).filter { $0.0.supplement.placement == .after }
                .map { AfterCut(end: $0.1, unit: $0.0.unit, supplement: $0.0.supplement, look: $0.0.look) }
            guard !after.isEmpty else { continue }
            if let paragraph = splitParagraph(of: entry.box) {
                let block = addAfterPiece(entry.box, in: paragraph, cuts: after, config: config)
                if let block, shrinking.contains(where: { $0 === entry.box }) { result.append(block) }
            } else {
                addAfter(entry.box, cuts: after, config: config)
            }
        }
        return result
    }

    private struct Cut {
        /// The unit's runs in its last box.
        let runs: Range<Int>
        let unit: Unit
        let supplement: BrowserTextSupplement
        let look: Look
    }

    private struct AfterCut {
        /// The end of the unit's runs in its last box, once the units replaced are.
        let end: Int
        let unit: Unit
        let supplement: BrowserTextSupplement
        let look: Look
    }

    /// The split paragraph `box` is a piece of.
    private static func splitParagraph(of box: BlockBox) -> BlockBox? {
        guard box.boxType == .anonymous, let paragraph = box.parentBox, paragraph.isSplitParagraph,
              paragraph.children.contains(where: { $0 === box }) else { return nil }
        return paragraph
    }

    /// Lays out the text of each `.replace` cut in place of its unit's text. The text stands
    /// where the unit ends, as text added after it does. The unit's characters stay before it,
    /// each a box of no size drawn as nothing (`InlineRun.ZeroWidthLead.hidden`), so every place
    /// in the unit is on the line and the page the text starts on: a bookmark, a search hit, an
    /// anchor or a scroll position in the unit goes there, and a page that starts partway
    /// through the text is a place of its own (`BrowserPageGeometry.buildPageAddedStarts`). An
    /// inline box's edges stay, around the text. Returns where each cut's runs now end.
    @inline(never)
    private static func replace(in box: BlockBox, cuts: [Cut], sourceText: NSString, config: BrowserLayoutConfig) -> [Int] {
        var ends = cuts.map(\.runs.upperBound)
        for index in cuts.indices.sorted(by: { cuts[$0].runs.lowerBound > cuts[$1].runs.lowerBound })
        where cuts[index].supplement.placement == .replace {
            let cut = cuts[index]
            let look = cut.look
            let range = cut.unit.range
            var runs = box.inlineRuns
            // An inside list marker stays: it opens the item, whatever its text.
            let replaced = cut.runs.filter { at in
                let run = runs[at]
                return run.decorationEdge == nil && !run.isHardBreak && !run.isListMarker
                    && run.sourceRange.location >= range.location && NSMaxRange(run.sourceRange) <= NSMaxRange(range)
            }
            guard let first = replaced.first else { continue }
            // A floated first letter is the unit's too: its characters go first, its box goes.
            let letters = cut.unit.parts.dropLast().filter { $0.box !== box }
            let hidden = letters.flatMap { part in part.box.inlineRuns[part.runs].compactMap { hiddenRun(of: $0, sourceText: sourceText) } }
                + replaced.compactMap { hiddenRun(of: runs[$0], sourceText: sourceText) }
            for at in replaced.reversed() { runs.remove(at: at) }
            let added = hidden + [text(cut.supplement, look: look, anchor: NSMaxRange(range), box: box, config: config)]
            runs.insert(contentsOf: added, at: first)
            box.inlineRuns = runs
            let shift = added.count - replaced.count
            for other in cuts.indices where ends[other] > first { ends[other] += shift }
            for part in letters { part.box.parentBox?.children.removeAll { $0 === part.box } }
        }
        return ends
    }

    /// The characters `run` holds of the source, each a box of no size drawn as nothing; nil for
    /// a run with none (generated text). A picture, an inline block or a ruby stands in as the
    /// characters it holds: its content is the unit's, which the replacement stands in for.
    private static func hiddenRun(of run: InlineRun, sourceText: NSString) -> InlineRun? {
        guard run.sourceRange.length > 0, !run.isGeneratedText, NSMaxRange(run.sourceRange) <= sourceText.length
        else { return nil }
        var style = run.style
        // Nothing that would give a box of no size room after it: spacing (the reader's too, which
        // an authored 0 wins over) and synthetic bold both widen each glyph's advance.
        style.letterSpacing = 0
        style.configBold = false
        style.fontWeight = min(style.fontWeight, 400)
        style.textEmphasisStyle = nil
        style.textCombineUpright = .none
        var hidden = InlineRun(text: sourceText.substring(with: run.sourceRange), style: style,
                               sourceRange: run.sourceRange, nodeID: run.nodeID)
        hidden.zeroWidthLead = .hidden
        return hidden
    }

    /// Splits `box`'s runs after each unit the client adds text to, with the text in a block of
    /// its own after them. The paragraph keeps its box, its background and its spacing, which
    /// follows its last block, and its floats.
    @inline(never)
    private static func addAfter(_ box: BlockBox, cuts: [AfterCut], config: BrowserLayoutConfig) {
        let runs = box.inlineRuns
        var children: [BlockBox] = []
        var start = 0
        let ordered = cuts.sorted { $0.end < $1.end }
        for cut in ordered {
            let isFirst = start == 0
            children.append(segment(Array(runs[start..<cut.end]), of: box, ownsFirstLine: isFirst && box.ownsFirstFormattedLine))
            children.append(added(cut.supplement, unit: cut.unit, look: cut.look, under: box,
                                  ownsFirstLine: isFirst && box.ownsFirstFormattedLine, config: config))
            start = cut.end
        }
        if start < runs.count {
            let rest = Array(runs[start...])
            if rest.contains(where: holdsContent), children.count >= 2 {
                children.append(segment(rest, of: box, ownsFirstLine: false))
            } else if let lastSegment = children.dropLast().last {
                // White space after the last unit stays with its text, before the addition.
                lastSegment.inlineRuns += rest
            }
        }
        children.last?.style.configParagraphSpacing = box.style.configParagraphSpacing
        // A list item's marker sits on its first line, which is now its first block's.
        children.first?.listMarkers = box.listMarkers
        box.listMarkers = []
        box.inlineRuns = []
        // Floats beside the text, a floated first letter, come first, as they were laid out
        // before the lines.
        box.children += children
        box.isSplitParagraph = true
    }

    /// Adds the text after a piece of a split paragraph as a block beside it, styled as the
    /// piece is, drawn with the decoration the client gives: a dialogue bubble's translation
    /// in a bubble of its own. The piece's units' texts are one block, a line each.
    @inline(never)
    private static func addAfterPiece(_ piece: BlockBox, in paragraph: BlockBox, cuts: [AfterCut],
                                      config: BrowserLayoutConfig) -> BlockBox? {
        guard let index = paragraph.children.firstIndex(where: { $0 === piece }) else { return nil }
        let ordered = cuts.sorted { $0.end < $1.end }
        guard let first = ordered.first, let last = ordered.last else { return nil }
        var supplement = first.supplement
        supplement.text = ordered.map(\.supplement.text).joined(separator: "\n")
        let block = added(supplement, unit: first.unit, look: first.look, under: paragraph, ownsFirstLine: true,
                          anchor: NSMaxRange(last.unit.range), config: config, style: piece.style)
        paragraph.children.insert(block, at: index + 1)
        return block
    }

    @inline(never)
    private static func segment(_ runs: [InlineRun], of box: BlockBox, ownsFirstLine: Bool) -> BlockBox {
        var style = BoxTreeBuilder.anonymousBlockStyle(inheriting: box.style)
        style.configParagraphSpacing = 0
        let result = BlockBox(style: style, boxType: .anonymous, inlineRuns: runs, ownsFirstFormattedLine: ownsFirstLine)
        result.parentBox = box
        result.debugNodeID = box.debugNodeID
        return result
    }

    /// The block the client's text is laid out in, standing where the unit ends (`anchor`, by
    /// default) with no character of its own.
    @inline(never)
    private static func added(_ supplement: BrowserTextSupplement, unit: Unit, look: Look, under box: BlockBox, ownsFirstLine: Bool,
                              anchor: Int? = nil, config: BrowserLayoutConfig,
                              style blockStyle: ComputedStyle? = nil) -> BlockBox {
        var style = blockStyle ?? BoxTreeBuilder.anonymousBlockStyle(inheriting: box.style)
        style.configParagraphSpacing = 0
        ComputedStylePropertyApplier.applyClientDeclarations(supplement.boxDeclarations, to: &style, parent: box.style,
                                                             config: config)
        let anchor = anchor ?? NSMaxRange(unit.range)
        // The text inside the inline boxes the unit's text is in, edges and all.
        var runs = look.startEdges.map { edge(of: $0, at: anchor) }
        runs.append(text(supplement, look: look, anchor: anchor, box: box, config: config))
        runs += look.endEdges.map { edge(of: $0, at: anchor) }
        let result = BlockBox(style: style, boxType: .anonymous, inlineRuns: runs, ownsFirstFormattedLine: ownsFirstLine)
        result.parentBox = box
        result.debugNodeID = box.debugNodeID
        result.hostDecoration = supplement.decoration
        return result
    }

    private static func edge(of run: InlineRun, at anchor: Int) -> InlineRun {
        var edge = InlineRun(text: run.text, style: run.style, sourceRange: NSRange(location: anchor, length: 0),
                             nodeID: run.nodeID)
        edge.inlineDecorations = run.inlineDecorations
        edge.decorationEdge = run.decorationEdge
        return edge
    }

    /// The client's text as a run, in the look of the unit's main text.
    @inline(never)
    private static func text(_ supplement: BrowserTextSupplement, look: Look, anchor: Int, box: BlockBox,
                             config: BrowserLayoutConfig) -> InlineRun {
        var style = look.main?.style ?? box.style
        // What belongs to the book's text and not to its translation: emphasis dots, upright
        // digits, letters spread for Han text.
        style.textEmphasisStyle = nil
        style.textCombineUpright = .none
        style.letterSpacing = nil
        if let language = supplement.language { style.language = language }
        ComputedStylePropertyApplier.applyClientDeclarations(supplement.textDeclarations, to: &style,
                                                             parent: look.main?.style ?? box.style, config: config)
        var run = InlineRun(text: supplement.text, style: style, sourceRange: NSRange(location: anchor, length: 0),
                            nodeID: look.main?.nodeID ?? box.debugNodeID)
        run.generated = .supplement
        run.inlineDecorations = look.main?.inlineDecorations ?? []
        return run
    }

    /// The unit's main text — the run covering most of it, not its first, which may be a bold
    /// lead-in (`<b>周明瑞：</b>…`) or a quotation mark a bubble hid — and the edges of the
    /// inline boxes it is in, outermost first at the start and innermost first at the end.
    /// 诡秘之主's `<span class="look">` headings are white on an orange inline box: text in
    /// their white without the box would not be seen.
    private struct Look {
        var main: InlineRun?
        var startEdges: [InlineRun] = []
        var endEdges: [InlineRun] = []
    }

    @inline(never)
    private static func look(of unit: Unit) -> Look {
        var look = Look()
        var longest = 0
        var box: BlockBox?
        for part in unit.parts {
            for run in part.box.inlineRuns[part.runs] where holdsContent(run) && run.atomic == nil {
                let length = run.text.utf16.count
                if length > longest { longest = length; look.main = run; box = part.box }
            }
        }
        guard let main = look.main, let box, !main.inlineDecorations.isEmpty else { return look }
        for decoration in main.inlineDecorations {
            let edges = box.inlineRuns.filter { ($0.decorationEdge != nil) && $0.inlineDecorations.first?.nodeID == decoration.nodeID }
            if let start = edges.first(where: { $0.decorationEdge == true }) { look.startEdges.append(start) }
            if let end = edges.last(where: { $0.decorationEdge == false }) { look.endEdges.insert(end, at: 0) }
        }
        return look
    }

    private static func holdsContent(_ run: InlineRun) -> Bool {
        guard run.decorationEdge == nil else { return false }
        return run.atomic != nil || run.inlineBlock != nil || run.ruby != nil || run.combined != nil
            || (run.zeroWidthLead != .hidden && !run.isGeneratedText && run.text.contains(where: { !$0.isWhitespace }))
    }
}
