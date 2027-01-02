import Foundation

/// `BrowserLayoutConfig.paragraphSegmenter` on a built box tree, before layout: offers the
/// client the chapter's paragraphs, then turns each paragraph it answers for into a
/// container of anonymous blocks, one per piece.
///
/// Only boxes change. A block boundary writes no character into the source text, and each
/// piece holds the very runs, cut at the piece's edges, that held its characters before, so
/// every offset into the chapter stays where it was. A hidden character keeps its offset in
/// a run of its own, shaped as a box of no size (`InlineRun.ZeroWidthLead.hidden`).
///
/// A picture and a ruby are units no edge cuts: each stays whole in one piece. A picture's
/// character (or, for one the client added, its place) is the paragraph's, but the paragraph
/// offered runs from its first character of text to its last, so a picture that does or does
/// not load changes nothing the client is asked: what lies beyond the text at either end (a
/// picture, a ruby over nothing but a picture, white space a missing picture would have
/// dropped) goes with the piece beside it, and a picture that did not load leaves only its
/// character.
///
/// The walk and the splitting run on a test thread's 512 KB stack in unoptimized builds:
/// the recursive walk holds no style, and the work on a paragraph is in `@inline(never)`
/// functions of its own (`NestingStackTests`).
enum ParagraphSegmentation {
    private struct Candidate {
        let box: BlockBox
        let range: NSRange
    }

    /// Splits the paragraphs the client answers for; the pieces that shrink to fit, for
    /// `measure` once the reader's text styling has run.
    static func apply(to root: BlockBox, sourceText: String, config: BrowserLayoutConfig) -> [BlockBox] {
        guard let segmenter = config.paragraphSegmenter, config.writingMode == .horizontal else { return [] }
        let text = sourceText as NSString
        var candidates: [Candidate] = []
        collect(root, text: text, into: &candidates)
        guard !candidates.isEmpty else { return [] }
        var shrinking: [BlockBox] = []
        let paragraphs = candidates.map {
            BrowserParagraph(sourceRange: $0.range, text: text.substring(with: $0.range), tag: $0.box.debugTag.lowercased())
        }
        var answered = Set<Int>()
        for answer in segmenter(paragraphs) where candidates.indices.contains(answer.paragraph) {
            let candidate = candidates[answer.paragraph]
            guard !cutsACluster(answer, in: candidate.range, of: text) else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter cuts a character in two; laid out whole"))
                continue
            }
            guard !cutsAUnit(answer, runs: candidate.box.inlineRuns) else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter cuts a ruby in two; laid out whole"))
                continue
            }
            guard answered.insert(answer.paragraph).inserted else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter answered a paragraph twice; the first answer kept"))
                continue
            }
            guard let pieces = split(candidate.box, range: candidate.range, by: answer, config: config) else {
                config.onDiagnostic?(CSSFrontendDiagnostic(
                    stage: .style, stylesheet: nil, semanticPath: "node[\(candidate.box.debugNodeID)]",
                    property: nil, message: "paragraphSegmenter pieces do not cover the paragraph; laid out whole"))
                continue
            }
            shrinking += pieces
        }
        return shrinking
    }

    /// Each piece that shrinks to fit as wide as its text, measured as it is shaped: in the
    /// reader's text styling, which may set it larger than its style says.
    @inline(never)
    static func measure(_ pieces: [BlockBox], config: BrowserLayoutConfig) {
        for piece in pieces {
            piece.shrinkToFitContentWidth = BoxTreeBuilder.maxContentWidth(of: piece, available: config.renderWidth,
                                                                           config: config)
        }
    }

    /// The paragraphs under `box`, in document order.
    private static func collect(_ box: BlockBox, text: NSString, into candidates: inout [Candidate]) {
        if let range = paragraphRange(of: box, text: text) {
            candidates.append(Candidate(box: box, range: range))
            return
        }
        guard descends(into: box) else { return }
        for child in box.children {
            collect(child, text: text, into: &candidates)
        }
    }

    /// Whether a paragraph inside `box` is in the chapter's normal flow.
    @inline(never)
    private static func descends(into box: BlockBox) -> Bool {
        !box.isOutOfFlow && !box.styleIsTable && !box.styleIsFlexContainer && !box.isInlineBlock
            && box.imageAttachment == nil
    }

    /// The characters of a block of text, pictures and ruby, contiguous in the source text but
    /// for pictures that did not load (a character with no run), from its first character of
    /// text to its last (`holdsText`); nil for any other box.
    @inline(never)
    private static func paragraphRange(of box: BlockBox, text: NSString) -> NSRange? {
        guard box.children.isEmpty, !box.inlineRuns.isEmpty, descends(into: box), !box.styleIsListItem,
              box.listMarkers.isEmpty, box.unanchoredListMarker == nil else { return nil }
        var start: Int?
        var end: Int?
        var reached: Int?
        for run in box.inlineRuns {
            guard isOffered(run) else { return nil }
            if let reached, run.sourceRange.location != reached {
                guard run.sourceRange.location > reached,
                      onlyPictures(NSRange(location: reached, length: run.sourceRange.location - reached), in: text)
                else { return nil }
            }
            reached = NSMaxRange(run.sourceRange)
            guard holdsText(run) else { continue }
            if start == nil { start = run.sourceRange.location }
            end = NSMaxRange(run.sourceRange)
        }
        guard let start, let end, end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// A run of text holding its characters one to one, a picture (its character, or none for
    /// one the client added) or a ruby.
    private static func isOffered(_ run: InlineRun) -> Bool {
        guard !run.isGeneratedText, run.decorationEdge == nil, run.inlineDecorations.isEmpty,
              run.inlineBlock == nil, run.combined == nil else { return false }
        if run.atomic != nil { return run.sourceRange.length <= 1 }
        if run.ruby != nil { return run.sourceRange.length > 0 }
        return run.sourceRange.length > 0 && run.text.utf16.count == run.sourceRange.length
    }

    /// Whether `run` is the paragraph's text whether its pictures load or not: not a picture,
    /// not a ruby over nothing but a picture (a missing picture leaves no ruby), not white
    /// space alone (a missing picture after it drops it, `BoxTreeBuilder.visibleRuns`).
    private static func holdsText(_ run: InlineRun) -> Bool {
        if run.atomic != nil { return false }
        if let ruby = run.ruby { return ruby.base.contains { $0.atomic == nil } }
        return run.isHardBreak || !run.text.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// Whether every character of `range` is a picture's (U+FFFC).
    private static func onlyPictures(_ range: NSRange, in text: NSString) -> Bool {
        guard NSMaxRange(range) <= text.length else { return false }
        return (range.location..<NSMaxRange(range)).allSatisfy { text.character(at: $0) == 0xFFFC }
    }

    /// Replaces `box`'s runs with one anonymous block per piece, and returns those that shrink
    /// to fit. nil, changing nothing, when the pieces do not cover `range` in order or cut a
    /// character in two.
    @inline(never)
    private static func split(_ box: BlockBox, range: NSRange, by answer: BrowserParagraphSegmentation,
                              config: BrowserLayoutConfig) -> [BlockBox]? {
        guard !answer.pieces.isEmpty else { return [] }
        var location = range.location
        for piece in answer.pieces {
            guard piece.sourceRange.location == location, piece.sourceRange.length > 0 else { return nil }
            location = NSMaxRange(piece.sourceRange)
        }
        guard location == NSMaxRange(range) else { return nil }
        var pieces: [BlockBox] = []
        var shrinking: [BlockBox] = []
        let owners = owners(of: box.inlineRuns, in: range, pieces: answer.pieces)
        let hidden = shownUnits(answer.hiddenRanges, runs: box.inlineRuns)
        if hidden != answer.hiddenRanges {
            config.onDiagnostic?(CSSFrontendDiagnostic(
                stage: .style, stylesheet: nil, semanticPath: "node[\(box.debugNodeID)]", property: nil,
                message: "paragraphSegmenter hides a picture or a ruby's base; shown"))
        }
        for (index, piece) in answer.pieces.enumerated() {
            guard let runs = runs(of: box.inlineRuns, in: piece.sourceRange, piece: index, owners: owners,
                                  hidden: hidden, textDeclarations: piece.textDeclarations, config: config)
            else { return nil }
            let made = pieceBox(piece, runs: runs, in: box, config: config)
            pieces.append(made)
            if piece.shrinksToFit { shrinking.append(made) }
        }
        box.inlineRuns = []
        box.children = pieces
        box.isSplitParagraph = true
        // The reader's paragraph spacing follows a paragraph's last line, once: the pieces
        // take none, and the paragraph keeps it below them, as room no margin collapses through.
        if box.styleParagraphSpacing > 0 {
            box.style.paddingBottom = BrowserLayoutSemanticContent.grown(
                box.style.paddingBottom, by: box.styleParagraphSpacing, fontSize: box.style.fontSize,
                rootFontSize: config.rootFontSize)
        }
        return shrinking
    }

    @inline(never)
    private static func pieceBox(_ piece: BrowserParagraphPiece, runs: [InlineRun], in box: BlockBox,
                                 config: BrowserLayoutConfig) -> BlockBox {
        var style = BoxTreeBuilder.anonymousBlockStyle(inheriting: box.style)
        ComputedStylePropertyApplier.applyClientDeclarations(piece.textDeclarations, to: &style, parent: box.style,
                                                             config: config)
        ComputedStylePropertyApplier.applyClientDeclarations(piece.boxDeclarations, to: &style, parent: box.style,
                                                             config: config)
        style.configParagraphSpacing = 0
        let result = BlockBox(style: style, boxType: .anonymous, inlineRuns: runs, ownsFirstFormattedLine: true)
        result.parentBox = box
        result.debugNodeID = box.debugNodeID
        result.hostDecoration = piece.decoration
        return result
    }

    /// The piece each run that goes whole into one piece goes in, by the run's index: a
    /// picture or a ruby into the piece holding its character or its base, a picture the
    /// client added, which has none, into the piece holding the character before it; a run
    /// beyond the paragraph's text at either end (a picture, white space) into the first or
    /// the last piece.
    @inline(never)
    private static func owners(of runs: [InlineRun], in paragraph: NSRange,
                               pieces: [BrowserParagraphPiece]) -> [Int: Int] {
        var owners: [Int: Int] = [:]
        for (index, run) in runs.enumerated() {
            let range = run.sourceRange
            if NSMaxRange(range) <= paragraph.location {
                owners[index] = 0
            } else if range.location >= NSMaxRange(paragraph) {
                owners[index] = pieces.count - 1
            } else if run.isAtomicUnit {
                let place = range.length > 0 ? range.location : range.location - 1
                owners[index] = pieces.firstIndex { NSLocationInRange(place, $0.sourceRange) } ?? pieces.count - 1
            }
        }
        return owners
    }

    /// `hidden` less the characters of pictures and rubies: a unit hides none of its own.
    @inline(never)
    private static func shownUnits(_ hidden: [NSRange], runs: [InlineRun]) -> [NSRange] {
        let units = runs.filter { $0.isAtomicUnit && $0.sourceRange.length > 0 }.map(\.sourceRange)
        guard !units.isEmpty else { return hidden }
        return hidden.flatMap { range -> [NSRange] in
            var parts = [range]
            for unit in units {
                parts = parts.flatMap { part -> [NSRange] in
                    let overlap = NSIntersectionRange(part, unit)
                    guard overlap.length > 0 else { return [part] }
                    return [NSRange(location: part.location, length: overlap.location - part.location),
                            NSRange(location: NSMaxRange(overlap), length: NSMaxRange(part) - NSMaxRange(overlap))]
                        .filter { $0.length > 0 }
                }
            }
            return parts
        }
    }

    /// The parts of `runs` inside `range`, cut at its edges and restyled, each hidden
    /// character in a run of its own shaped with no width; the runs `owners` gives piece
    /// `piece`, whole. nil when an edge falls inside a character.
    @inline(never)
    private static func runs(of runs: [InlineRun], in range: NSRange, piece: Int, owners: [Int: Int],
                             hidden: [NSRange], textDeclarations: String, config: BrowserLayoutConfig) -> [InlineRun]? {
        var result: [InlineRun] = []
        for (index, run) in runs.enumerated() {
            var range = range
            if let owner = owners[index] {
                guard owner == piece else { continue }
                if run.isAtomicUnit {
                    result.append(restyledUnit(run, textDeclarations: textDeclarations, config: config))
                    continue
                }
                range = run.sourceRange
            }
            let overlap = NSIntersectionRange(run.sourceRange, range)
            guard overlap.length > 0 else { continue }
            let units = Array(run.text.utf16)
            var style = run.style
            if !textDeclarations.isEmpty {
                ComputedStylePropertyApplier.applyClientDeclarations(textDeclarations, to: &style, parent: run.style,
                                                                     config: config)
            }
            for part in parts(of: overlap, hidden: hidden, units: units, unitsStart: run.sourceRange.location) {
                let offset = part.range.location - run.sourceRange.location
                let text = String(decoding: units[offset..<(offset + part.range.length)], as: UTF16.self)
                var cut = InlineRun(text: text, style: style, sourceRange: part.range, nodeID: run.nodeID,
                                    linkTarget: run.linkTarget, isHardBreak: run.isHardBreak)
                if part.hidden {
                    cut.zeroWidthLead = .hidden
                } else if part.range.location == run.sourceRange.location {
                    cut.zeroWidthLead = run.zeroWidthLead
                }
                // A piece starts a line of its own, where a collapsible space has no width
                // (CSS Text 3 §4.1.2); it stays in the source text, as one that collapses
                // across an element's edge does.
                if result.isEmpty, !part.hidden, text.first == " ", collapsesSpaces(style) {
                    cut.zeroWidthLead = .collapsedSpace
                }
                result.append(cut)
            }
        }
        return result
    }

    /// `range` cut so that each hidden UTF-16 unit is a part of its own. A character outside
    /// the Basic Multilingual Plane is two units and stays shown.
    private static func parts(of range: NSRange, hidden: [NSRange], units: [UInt16],
                              unitsStart: Int) -> [(range: NSRange, hidden: Bool)] {
        var result: [(range: NSRange, hidden: Bool)] = []
        var shownStart = range.location
        for location in range.location..<NSMaxRange(range) {
            let unit = units[location - unitsStart]
            guard !UTF16.isLeadSurrogate(unit), !UTF16.isTrailSurrogate(unit),
                  hidden.contains(where: { NSLocationInRange(location, $0) }) else { continue }
            if location > shownStart {
                result.append((NSRange(location: shownStart, length: location - shownStart), false))
            }
            result.append((NSRange(location: location, length: 1), true))
            shownStart = location + 1
        }
        if NSMaxRange(range) > shownStart {
            result.append((NSRange(location: shownStart, length: NSMaxRange(range) - shownStart), false))
        }
        return result
    }

    /// A picture or a ruby, whole, restyled as the piece's text: a ruby's reading keeps its
    /// size against its base, so a piece that sets the text larger sets the reading larger by
    /// as much, not as large.
    @inline(never)
    private static func restyledUnit(_ run: InlineRun, textDeclarations: String,
                                     config: BrowserLayoutConfig) -> InlineRun {
        guard !textDeclarations.isEmpty else { return run }
        var style = run.style
        ComputedStylePropertyApplier.applyClientDeclarations(textDeclarations, to: &style, parent: run.style,
                                                             config: config)
        let ruby = run.ruby.map { restyled($0, textDeclarations: textDeclarations, config: config) }
        return InlineRun(text: run.text, style: style, sourceRange: run.sourceRange, nodeID: run.nodeID,
                         linkTarget: run.linkTarget, atomic: run.atomic, ruby: ruby)
    }

    /// A ruby restyled: each reading scaled as the first piece of the base it stands over was.
    @inline(never)
    private static func restyled(_ unit: RubyInlineUnit, textDeclarations: String,
                                 config: BrowserLayoutConfig) -> RubyInlineUnit {
        var unit = unit
        var scales: [CGFloat] = []
        for index in unit.base.indices {
            let piece = unit.base[index]
            var style = piece.style
            ComputedStylePropertyApplier.applyClientDeclarations(textDeclarations, to: &style, parent: piece.style,
                                                                 config: config)
            scales.append(piece.style.fontSize > 0 ? style.fontSize / piece.style.fontSize : 1)
            unit.base[index] = RubyInlinePiece(text: piece.text, style: style, sourceRange: piece.sourceRange,
                                               nodeID: piece.nodeID, linkTarget: piece.linkTarget,
                                               atomic: piece.atomic, combined: piece.combined)
        }
        func restyle(_ annotation: inout RubyAnnotation, over pieces: Range<Int>) {
            let scale = scales.indices.contains(pieces.lowerBound) ? scales[pieces.lowerBound] : 1
            for index in annotation.pieces.indices {
                let piece = annotation.pieces[index]
                annotation.pieces[index] = RubyAnnotationPiece(
                    text: piece.text, style: readingStyle(piece.style, scale: scale, textDeclarations: textDeclarations,
                                                          config: config),
                    nodeID: piece.nodeID, linkTarget: piece.linkTarget, atomic: piece.atomic, combined: piece.combined)
            }
        }
        restyle(&unit.annotation, over: unit.base.indices)
        for index in unit.inner.indices { restyle(&unit.inner[index].annotation, over: unit.inner[index].pieces) }
        return unit
    }

    /// A reading's style under the piece's text declarations: their colour, family and weight,
    /// its own size scaled as the base's was, its own letter spacing.
    private static func readingStyle(_ original: ComputedStyle, scale: CGFloat, textDeclarations: String,
                                     config: BrowserLayoutConfig) -> ComputedStyle {
        var style = original
        ComputedStylePropertyApplier.applyClientDeclarations(textDeclarations, to: &style, parent: original,
                                                             config: config)
        style.fontSize = original.fontSize * scale
        style.letterSpacing = original.letterSpacing
        style.finalizeLineHeight(rootFontSize: config.rootFontSize)
        return style
    }

    /// Whether a piece's edge falls inside a ruby's base: a ruby stays whole in one piece.
    @inline(never)
    private static func cutsAUnit(_ answer: BrowserParagraphSegmentation, runs: [InlineRun]) -> Bool {
        let units = runs.filter { $0.ruby != nil && $0.sourceRange.length > 1 }.map(\.sourceRange)
        guard !units.isEmpty else { return false }
        return answer.pieces.dropFirst().contains { piece in
            units.contains { $0.location < piece.sourceRange.location && piece.sourceRange.location < NSMaxRange($0) }
        }
    }

    /// Whether a piece's edge, or a hidden range's inside the paragraph, falls inside a
    /// character as the reader sees it: a surrogate pair, a letter and its combining marks,
    /// an emoji sequence.
    @inline(never)
    private static func cutsACluster(_ answer: BrowserParagraphSegmentation, in paragraph: NSRange,
                                     of text: NSString) -> Bool {
        let hidden = answer.hiddenRanges.map { NSIntersectionRange($0, paragraph) }.filter { $0.length > 0 }
        let edges = answer.pieces.flatMap { [$0.sourceRange.location, NSMaxRange($0.sourceRange)] }
            + hidden.flatMap { [$0.location, NSMaxRange($0)] }
        return edges.contains { edge in
            edge > paragraph.location && edge < NSMaxRange(paragraph)
                && text.rangeOfComposedCharacterSequence(at: edge).location != edge
        }
    }

    private static func collapsesSpaces(_ style: ComputedStyle) -> Bool {
        switch style.whiteSpace {
        case .normal, .nowrap, .preLine: return true
        case .pre, .preWrap: return false
        }
    }
}
