import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreTextTypography

/// One unit of inline content. `text` arrives ALREADY whitespace-collapsed by
/// `BoxTreeBuilder` (per `WhiteSpaceMode`); `sourceRange` is the run's span in
/// the chapter `sourceText`; `atomic` non-nil means a replaced element (image).
struct InlineRun {
    let text: String
    let style: ComputedStyle
    let sourceRange: NSRange
    let nodeID: Int
    let linkTarget: String?
    /// True for `<br>`: the text is "\n" and must survive all whitespace modes.
    let isHardBreak: Bool
    let atomic: AtomicInline?
    var ruby: RubyInlineUnit?
    /// Authored 縦中横: one upright cell holding these characters set horizontally.
    let combined: CombinedUprightUnit?
    /// An inline-block's content box, built and laid out as its own block
    /// container and placed on the line as one atomic box (CSS 2.1 §9.2.2).
    let inlineBlock: BlockBox?
    /// Shared immutable chapter attributes, indexed by source UTF-16 offsets.
    var attributedSource: NSAttributedString? = nil
    var inlineDecorations: [InlineDecoration] = []
    /// A shaped-only inline box edge; true is inline-start, false inline-end.
    /// It reserves advance without inserting anything into chapter sourceText.
    var decorationEdge: Bool? = nil
    /// Generated content (a `q`'s quotation marks, an inside list marker): `text` is shaped
    /// and drawn, and `sourceRange` is empty where it stands. One byte, where a field more
    /// would grow every frame that copies a run on the CI toolchain (`NestingStackTests`).
    var generated: GeneratedText? = nil
    var isGeneratedText: Bool { generated != nil }
    /// An inside list marker: the group it opens still starts where its source does, so
    /// white space that would lead the group is dropped.
    var isListMarker: Bool { generated == .listMarker }
    /// The run's first character (all of it, when `hidden`) stays in the source text, which
    /// reading positions count, and takes no width on its line (`ZeroWidthLead`). One byte, as
    /// `generated` is.
    var zeroWidthLead: ZeroWidthLead = .none
    var leadIsZeroWidth: Bool { zeroWidthLead != .none }

    enum ZeroWidthLead: UInt8 {
        case none
        /// A collapsible space that follows another across an element's boundary, so it
        /// collapses (CSS Text 3 §4.1.1). Measured, WKWebView iOS 27.2: `甲乙 <span> 丙丁</span>`
        /// keeps one space between them.
        case collapsedSpace
        /// Characters the client hid, alone in their run: a quotation mark a bubble hides
        /// (`BrowserParagraphSegmentation.hiddenRanges`), the text a unit's replacement stands
        /// in for (`BrowserTextSupplement.Placement.replace`). Each is shaped and measured as a
        /// box of no size and drawn as nothing.
        case hidden
    }

    enum GeneratedText: UInt8 {
        case content
        case listMarker
        /// Text the client lays out with a unit of the chapter (`BrowserTextSupplement`).
        case supplement
    }

    /// `text` as it is shaped.
    var shapedText: String { leadIsZeroWidth ? "\u{200B}" + text.dropFirst() : text }

    init(
        text: String,
        style: ComputedStyle,
        sourceRange: NSRange = NSRange(location: 0, length: 0),
        nodeID: Int = -1,
        linkTarget: String? = nil,
        isHardBreak: Bool = false,
        atomic: AtomicInline? = nil,
        ruby: RubyInlineUnit? = nil,
        combined: CombinedUprightUnit? = nil,
        inlineBlock: BlockBox? = nil
    ) {
        self.text = text
        self.style = style
        self.sourceRange = sourceRange
        self.nodeID = nodeID
        self.linkTarget = linkTarget
        self.isHardBreak = isHardBreak
        self.atomic = atomic
        self.ruby = ruby
        self.combined = combined
        self.inlineBlock = inlineBlock
        assert([atomic != nil, ruby != nil, combined != nil, inlineBlock != nil].filter { $0 }.count <= 1,
               "inline image, ruby, combined and inline-block payloads are mutually exclusive")
    }

    /// One unbreakable U+FFFC unit in the shaped string rather than text.
    var isAtomicUnit: Bool { atomic != nil || ruby != nil || combined != nil || inlineBlock != nil }
}

/// Inline formatting: builds the attributed string from pre-collapsed runs,
/// shapes text via CoreText (CoreTextLineBreaker), and stacks line boxes under
/// the CSS line-height model. Runs carry source ranges; line-run slices keep
/// them so fragments can trace back to the source text.
enum InlineLayout {

    /// Shared whitespace collapse for one text node. `\n` (from `<br>` or
    /// preserved newlines) is never collapsed away. Collapsing per CSS mode:
    /// - normal / nowrap: all whitespace runs (incl. `\n`) → single space
    /// - pre / preWrap: verbatim
    /// - preLine: horizontal whitespace runs → single space, `\n` preserved
    static func collapseText(_ text: String, mode: WhiteSpaceMode) -> String {
        switch mode {
        case .normal, .nowrap:
            // CSS Text §4.1 — ONLY space, tab, line feed, carriage return and
            // form feed are collapsible. `\s` is wrong here: ICU expands it to
            // \p{Z}, which swallows U+00A0 NO-BREAK SPACE. A page whose only
            // content is `<p>&#160;</p>` (the 掌阅 full-screen background-image
            // page: 36+ chapters in 红楼梦) then produced zero runs, zero lines
            // and zero pages, so its body background-image never got a page to
            // paint on and the chapter was reported empty-renderable-content.
            return text.replacingOccurrences(of: #"[ \t\n\r\f]+"#, with: " ", options: .regularExpression)
        case .pre, .preWrap:
            return text
        case .preLine:
            return text.replacingOccurrences(of: #"[ \t\r\f]+"#, with: " ", options: .regularExpression)
        }
    }

    static func layoutLines(
        runs: [InlineRun],
        context: InlineFormattingContext,
        cursorSink: ((InlineLayoutCursor) -> Void)? = nil
    ) -> [LayoutLine] {
        guard !runs.isEmpty else { return [] }
        let maxWidth = context.containingInlineSize
        let lineHeight = context.lineHeight
        let sourceText = context.sourceText
        let fontResolver = context.fontResolver
        let floatContext = context.floatContext
        let blockOffsetY = context.blockOffsetY

        // Cache the FINAL font, including cascade and synthetic traits. Caching
        // only the publication callback still rebuilt the cascade per line.
        let fonts = context.fontCache ?? InlineFontCache()
        func resolveFont(_ style: ComputedStyle) -> PlatformFont {
            fonts.resolve(style) { resolvedFont(for: style, resolver: fontResolver) }
        }

        // Build the attributed string mirroring the runs. Atomic runs become
        // U+FFFC with a CTRunDelegate sized to the image so the line breaker
        // treats them as atomic, unbreakable boxes.
        let attributed = NSMutableAttributedString()
        var runAttributedStart: [Int] = []   // attributed-string offset per run
        var runShapedLength: [Int] = []      // its length there; the runs lie end to end
        var attributedCursor = 0
        var delegateBoxes: [AtomicInlineBox] = []
        var measuredRuby: [Int: RubyBox] = [:]
        var measuredCombined: [Int: CombinedUprightBox] = [:]
        var rubyDelegateBoxes: [RubyRunDelegateBox] = []
        for (index, run) in runs.enumerated() {
            let edgeText = run.decorationEdge == nil ? nil : shapedEdge(at: index, in: runs)
            runAttributedStart.append(attributedCursor)
            runShapedLength.append(edgeText.map { ($0 as NSString).length } ?? shapedLength(of: run))
            if let isStart = run.decorationEdge, let edgeText {
                let width = edgeAdvance(run.style, isStart: isStart, context: context)
                let box = AtomicInlineBox(width: width, ascent: 0, descent: 0)
                delegateBoxes.append(box)
                var callbacks = AtomicInlineBox.callbacks
                let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
                let edge = NSMutableAttributedString(string: edgeText, attributes: [.font: resolveFont(run.style)])
                // An edge inside a stretch that does not wrap leaves it unbroken: the breaker
                // breaks there only between two characters that both carry the attribute.
                if run.style.whiteSpace == .nowrap {
                    edge.addAttribute(TextBreakingAttributes.noWrap, value: true,
                                      range: NSRange(location: 0, length: edge.length))
                }
                edge.addAttribute(kCTRunDelegateAttributeName as NSAttributedString.Key,
                    value: delegate as Any, range: (edgeText as NSString).range(of: "\u{FFFC}"))
                attributed.append(edge)
            } else if let unit = run.ruby {
                let ruby = RubyInlineLayout.measure(unit: unit, fontResolver: fontResolver, fonts: fonts,
                                                    attributedSource: run.attributedSource,
                                                    writingMode: context.writingMode, cjkTypographyStyle: context.cjkTypographyStyle)
                measuredRuby[index] = ruby
                let box = RubyRunDelegateBox(ruby)
                rubyDelegateBoxes.append(box)
                var callbacks = RubyRunDelegateBox.callbacks
                let delegate = CTRunDelegateCreate(
                    &callbacks,
                    Unmanaged.passRetained(box).toOpaque()
                )
                var attributes: [NSAttributedString.Key: Any] = [
                    kCTRunDelegateAttributeName as NSAttributedString.Key: delegate as Any,
                    .font: resolveFont(run.style),
                ]
                // Ruby is atomic in the parent string, but a regex line-height
                // on its base still contributes to that parent's line box.
                var requestedHeight: CGFloat = 0
                run.attributedSource?.enumerateAttribute(.paragraphStyle, in: run.sourceRange) { value, _, _ in
                    if let paragraph = value as? NSParagraphStyle {
                        requestedHeight = max(requestedHeight, paragraph.minimumLineHeight)
                    }
                }
                if requestedHeight > 0 {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.minimumLineHeight = requestedHeight
                    attributes[.paragraphStyle] = paragraph
                }
                attributed.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
            } else if let unit = run.combined {
                // One upright cell, an em down the column and an em across it, centred on
                // the column's centre line like an ideograph; the walker draws the
                // characters horizontally inside it.
                let combined = CombinedUprightLayout.measure(
                    unit: unit, fontResolver: fontResolver, attributedSource: run.attributedSource,
                    cjkTypographyStyle: context.cjkTypographyStyle)
                measuredCombined[index] = combined
                let box = AtomicInlineBox(width: combined.em, ascent: combined.em / 2, descent: combined.em / 2)
                delegateBoxes.append(box)
                var callbacks = AtomicInlineBox.callbacks
                let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
                attributed.append(NSAttributedString(string: "\u{FFFC}", attributes: [
                    kCTRunDelegateAttributeName as NSAttributedString.Key: delegate as Any,
                    .font: resolveFont(run.style),
                ]))
            } else if let unit = run.inlineBlock {
                // Laid out by BlockLayout before shaping; it sits on the line on
                // its own baseline, so its box reaches below the line's baseline.
                let metrics = unit.atomicInlineMetrics(verticalAlignOffset: run.style.verticalAlignOffset)
                let box = AtomicInlineBox(width: metrics.width, ascent: metrics.ascent, descent: metrics.descent)
                delegateBoxes.append(box)
                var callbacks = AtomicInlineBox.callbacks
                let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
                attributed.append(NSAttributedString(string: "\u{FFFC}", attributes: [
                    kCTRunDelegateAttributeName as NSAttributedString.Key: delegate as Any,
                    .font: resolveFont(run.style),
                ]))
            } else if let atomic = run.atomic {
                // CSS 2.1 §10.8.1: an inline replaced element with
                // `vertical-align: baseline` sits with its BOTTOM margin edge ON
                // the baseline. Across a vertical line it is centred on the
                // central baseline instead (`AtomicInline.descent`).
                let box = AtomicInlineBox(width: atomic.usedSize.width,
                                          ascent: atomic.usedSize.height - atomic.descent,
                                          descent: atomic.descent)
                delegateBoxes.append(box)
                var callbacks = AtomicInlineBox.callbacks
                let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
                attributed.append(NSAttributedString(string: "\u{FFFC}", attributes: [
                    kCTRunDelegateAttributeName as NSAttributedString.Key: delegate as Any,
                    .font: resolveFont(run.style),
                ]))
            } else {
                attributed.append(plainText(of: run, attributes: textAttributes(
                    for: run.style, resolver: fontResolver, font: resolveFont(run.style))))
                let whole = NSRange(location: runAttributedStart[index], length: attributed.length - runAttributedStart[index])
                switch run.zeroWidthLead {
                case .none, .collapsedSpace:
                    break
                case .hidden:
                    // A box of no size, as an inline box's edge is: a glyph run of its own.
                    // A zero-width space joins the glyph before it, and CoreText puts the
                    // boundary before one that ends a line at that glyph's start (`「好」`
                    // with both quotes hidden measured 好 0 wide and the closing quote 17).
                    let box = AtomicInlineBox(width: 0, ascent: 0, descent: 0)
                    delegateBoxes.append(box)
                    var callbacks = AtomicInlineBox.callbacks
                    let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
                    attributed.replaceCharacters(in: whole, with: String(repeating: "\u{FFFC}", count: whole.length))
                    attributed.addAttributes([kCTRunDelegateAttributeName as NSAttributedString.Key: delegate as Any,
                                              Self.hiddenCharacter: true], range: whole)
                }
            }
            // Only genuine text runs shift with the text baseline; replaced
            // and delegate-backed runs align by their own box. Across a
            // vertical line the shift is the same amount towards the line's
            // over side, the right in vertical-rl (measured, WebKit iOS 27.2:
            // `sup` 6.67 and `sub` 4.39 at 17px, as horizontally); Core Text
            // applies it to vertical runs along the line's ascent, which the
            // drawer turns to the right.
            if run.style.verticalAlignOffset != 0, !run.isAtomicUnit, run.decorationEdge == nil {
                attributed.addAttribute(
                    .baselineOffset, value: run.style.verticalAlignOffset,
                    range: NSRange(location: runAttributedStart[index], length: runShapedLength[index]))
            }
            attributedCursor += runShapedLength[index]
        }

        keepAddedPicturesWithText(in: attributed, runs: runs, starts: runAttributedStart, lengths: runShapedLength)

        // The runs `range` meets, in order. A line reads only its own runs: walking
        // the whole paragraph's for every line is quadratic in a block of thousands
        // of rubies (1323 of the Aozora corpus spent most of its layout there).
        func runIndices(meeting range: NSRange) -> Range<Int> {
            var low = 0, high = runs.count
            while low < high {
                let mid = (low + high) / 2
                if runAttributedStart[mid] + runShapedLength[mid] <= range.location { low = mid + 1 } else { high = mid }
            }
            var end = low
            while end < runs.count, runAttributedStart[end] < NSMaxRange(range) { end += 1 }
            return low..<end
        }

        // CJK text in its language's font, its punctuation where its style puts it, in
        // both orientations and both engines; vertical orientation below reads the fonts
        // this chooses.
        if let style = context.cjkTypographyStyle {
            let vertical = context.writingMode == .verticalRTL
            ReaderPerfTrace.span(.cjkTypographyPrepare, metadata: .init(
                characterCount: attributed.length, writingMode: vertical ? "vertical" : "horizontal")) {
                CJKTypography.apply(to: attributed, style: style, vertical: vertical)
            }
        }

        if context.writingMode == .verticalRTL {
            applyVerticalOrientation(to: attributed)
        }
        let rightToLeft = paragraphIsRightToLeft(context, runs)
        if rightToLeft { setRightToLeftBase(of: attributed) }

        let cssHeight = lineHeight ?? runs.first?.style.lineHeight
        let lineSpacing = runs.first?.style.configLineSpacing ?? 0
        // The first line's root inline box (its block's font), in which list
        // markers across a vertical line take their room and find their place:
        // not its first box nor its largest (S001d 14-span-*: a 34px span at the
        // start leaves the column at 34, a 10.2px one still widens it to 25).
        let markerLineExtent: CGFloat? = context.writingMode == .verticalRTL && !context.listMarkers.isEmpty
            ? (context.paragraphStyle ?? runs.first?.style).map {
                let extent = roundedContentExtent(resolveFont($0))
                return extent.ascent + extent.descent
            }
            : nil
        // Half-leading belongs to the inline box, not its glyph ink bounds.
        // Keep the existing vertical/ruby metrics while resolving horizontal
        // text struts and replaced elements independently around the baseline.
        // The one half-leading split (CSS 2.1 §10.8.1) for the strut and every
        // text range. Two algebraically equal copies rounded differently, so a
        // strut with the text's own font and line-height outvoted it by an ULP.
        func inlineBox(_ font: PlatformFont, lineHeight: CGFloat?) -> (above: CGFloat, below: CGFloat) {
            halfLeadingBox(font, lineHeight: lineHeight)
        }
        // A text range's inline box, as WebKit sizes it from its primary font
        // and the fonts that fall back for it (`enclosingAscentDescentWithFallbackFonts`):
        // a fallback font counts only at `line-height: normal`, with its own
        // content area and no leading. The primary is the font the run asked
        // for (`asked`), and its fallbacks are the ones Core Text's cascade
        // picks for it over the range's text, not a CJK stand-in: WebKit draws
        // Han in the system font through the system's own cascade. Measured,
        // WKWebView iOS 27.2 (S001h): Han in Georgia, the system font, Helvetica
        // and PingFang keep a 25.5px line at 25.5; at `normal` Georgia's grows
        // to PingFang TC's 19 + 6, the system font's to its cascade's 17 + 5.
        func textBox(asked: PlatformFont, requested: CGFloat?, range: NSRange,
                     language: Any?) -> (above: CGFloat, below: CGFloat) {
            guard requested == nil else { return inlineBox(asked, lineHeight: requested) }
            var box = inlineBox(asked, lineHeight: nil)
            for fallback in fallbackFonts(for: asked, range: range, language: language) {
                let content = roundedContentExtent(fallback)
                box = (max(box.above, content.ascent), max(box.below, content.descent))
            }
            return box
        }
        // The fonts Core Text's cascade draws `range` in when `asked` lacks
        // some of its characters.
        func fallbackFonts(for asked: PlatformFont, range: NSRange, language: Any?) -> [PlatformFont] {
            Self.fallbackFonts(for: asked, text: (attributed.string as NSString).substring(with: range),
                               language: language)
        }
        // A vertical inline box at `line-height: normal`: the tallest content
        // area among its font and the ones that fall back for its text, half
        // either side of the central baseline (WebKit halves each font's height
        // about the ideographic baseline). Measured, WKWebView iOS 27.2: a plain
        // 17px PingFang column at `normal` is 25 wide (19 + 6), a 10.625px
        // `sup` at `normal` in it 16 (12 + 4).
        func normalVerticalExtent(asked: PlatformFont, range: NSRange, language: Any?) -> CGFloat {
            ([asked] + fallbackFonts(for: asked, range: range, language: language)).map {
                let content = roundedContentExtent($0)
                return content.ascent + content.descent
            }.max() ?? 0
        }
        func lineMetrics(_ info: CoreTextLineBreaker.LineBreak) -> (height: CGFloat, baseline: CGFloat) {
            var above: CGFloat = -.greatestFiniteMagnitude
            var below: CGFloat = -.greatestFiniteMagnitude
            if let strut = context.paragraphStyle, context.writingMode == .horizontal {
                (above, below) = inlineBox(resolveFont(strut), lineHeight: strut.lineHeight)
            }
            // A list marker takes no room along the line but sits on its first
            // one, growing it. Horizontally it is an inline box of its own, in
            // the list item's font and line-height; across a vertical line it
            // takes the root inline box's content area about the central line,
            // with no leading (measured, design §10).
            if info.range.location == 0 {
                if context.writingMode == .horizontal {
                    for marker in context.listMarkers {
                        above = max(above, marker.above)
                        below = max(below, marker.below)
                    }
                } else if let markerLineExtent {
                    above = max(above, markerLineExtent / 2)
                    below = max(below, markerLineExtent / 2)
                }
            }
            // A vertical line of text and images: every inline box sits on the
            // central baseline, its line-height split evenly either side and
            // carried by its baseline shift, the root inline box among them
            // (measured, WebKit iOS 27.2: a `big` at 1.5 widens a 25.5 column
            // to 30.58, a `sup` to 30.03, a `sub` to 27.77, a 30px span to 45,
            // whether the shifted text stands upright or lies on its side).
            // An image stands on it too, centred across the column (measured,
            // WKWebView iOS 26.5, fixture S005a: a 40-wide image widens a 25
            // column to 40, a 60×60 one to 60, a 17×17 one not at all).
            // A line with ruby, an inline-block or a combined cell keeps the
            // Core Text extent below.
            let lineRunIndices = runIndices(meeting: info.range)
            let centredColumn = context.writingMode != .horizontal && lineRunIndices.allSatisfy { index in
                let run = runs[index]
                let part = NSIntersectionRange(info.range, NSRange(location: runAttributedStart[index], length: runShapedLength[index]))
                return part.length == 0 || run.decorationEdge != nil
                    || (run.ruby == nil && run.inlineBlock == nil && run.combined == nil)
            }
            for index in lineRunIndices {
                let run = runs[index]
                let part = NSIntersectionRange(info.range, NSRange(location: runAttributedStart[index], length: runShapedLength[index]))
                // A hidden character is a box of no size (`ZeroWidthLead.hidden`): its font
                // grows no line.
                guard part.length > 0, run.decorationEdge == nil, run.zeroWidthLead != .hidden else { continue }
                let font = resolveFont(run.style)
                // The run's own line-height: an inline box at `normal` is sized
                // by its fonts, not its block's line-height (CSS Inline 3 §5.2,
                // WebKit `setLayoutBoundsForInlineBox`). Measured, WKWebView iOS
                // 27.2, redchamber-vertical spine 92: a `sup` at `normal` in a
                // 160% column widens it 1.06, not the 6.67 its block's would.
                let cssRequested = run.style.lineHeight
                if centredColumn, let atomic = run.atomic {
                    // Its own box, unshifted, as the walker places it.
                    above = max(above, atomic.usedSize.height - atomic.descent)
                    below = max(below, atomic.descent)
                } else if centredColumn {
                    // The style's shift, not the attribute: text on its side
                    // also carries `CJKTypography`'s centring offset there.
                    let shift = run.style.verticalAlignOffset
                    attributed.enumerateAttributes(in: part) { attributes, range, _ in
                        let used = attributes[.font] as? PlatformFont ?? font
                        let asked = attributes[CJKTypography.replacedFontAttribute] as? PlatformFont ?? used
                        var requested = cssRequested ?? normalVerticalExtent(
                            asked: asked, range: range,
                            language: attributes[kCTLanguageAttributeName as NSAttributedString.Key])
                        if let p = attributes[.paragraphStyle] as? NSParagraphStyle, p.minimumLineHeight > 0 {
                            requested = max(requested, p.minimumLineHeight)
                        }
                        above = max(above, requested / 2 + shift)
                        below = max(below, requested / 2 - shift)
                    }
                } else if run.atomic != nil || run.ruby != nil || run.inlineBlock != nil || context.writingMode != .horizontal {
                    // The only paragraph style in this string is a Reader
                    // rule's line-height (the ruby run above forwards its
                    // base's; atomic runs never carry one). It must still size
                    // the line box, as it did before half-leading: spread the
                    // extra height evenly around the line's content.
                    var ruleLineHeight: CGFloat = 0
                    attributed.enumerateAttribute(.paragraphStyle, in: part) { value, _, _ in
                        if let p = value as? NSParagraphStyle {
                            ruleLineHeight = max(ruleLineHeight, p.minimumLineHeight)
                        }
                    }
                    let leading = max(0, ruleLineHeight - info.ascent - info.descent) / 2
                    above = max(above, info.ascent + leading)
                    below = max(below, info.descent + leading)
                } else {
                    // Half-leading per font range. A Reader rule can replace
                    // the CSS font on part of the run (regex font size); that
                    // range keeps at least its own ink height unless the rule
                    // also set a line-height, so its enlarged glyphs never
                    // reach into the neighbouring lines.
                    attributed.enumerateAttributes(in: part) { attributes, range, _ in
                        let used = attributes[.font] as? PlatformFont ?? font
                        // A CJK stand-in draws the run's own text: only a font a rule
                        // chose makes this a range with a font of its own.
                        let asked = attributes[CJKTypography.replacedFontAttribute] as? PlatformFont ?? used
                        let content = roundedContentExtent(used)
                        let ink = content.ascent + content.descent
                        var requested = cssRequested
                        if let p = attributes[.paragraphStyle] as? NSParagraphStyle, p.minimumLineHeight > 0 {
                            requested = max(requested ?? 0, p.minimumLineHeight)
                        } else if asked.fontName != font.fontName || asked.pointSize != font.pointSize {
                            requested = max(requested ?? ink, ink)
                        }
                        let box = textBox(asked: asked, requested: requested, range: range,
                                          language: attributes[kCTLanguageAttributeName as NSAttributedString.Key])
                        // A baseline-shifted range drags its inline box along,
                        // growing the line box on the side it shifted towards.
                        let shift = attributes[.baselineOffset] as? CGFloat ?? 0
                        above = max(above, box.above + shift)
                        below = max(below, box.below - shift)
                    }
                }
                // A ruby's annotations, which its placeholder leaves out: their
                // room on a block's first line, and as CSS Ruby sizes it on the
                // lines after (`RubyBox`).
                if let ruby = measuredRuby[index] {
                    let first = info.range.location == 0
                    above = max(above, first ? ruby.ascent : ruby.followingAscent)
                    below = max(below, first ? ruby.descent : ruby.followingDescent)
                }
                // Emphasis marks sit outside the run's content box on their
                // side and grow the line to hold them, whether or not this
                // line's characters take one (`TextEmphasisLayout`; measured:
                // a `，` alone with marks still grows its line to 35.25).
                if TextEmphasisLayout.marks(run),
                   let placement = TextEmphasisLayout.placement(
                    style: run.style, font: font, vertical: context.writingMode != .horizontal, fonts: fonts),
                   !(run.ruby != nil && placement.over) {
                    let shift = run.style.verticalAlignOffset
                    if placement.over {
                        above = max(above, placement.reach + shift)
                    } else {
                        below = max(below, placement.reach - shift)
                    }
                }
            }
            if centredColumn, let root = context.paragraphStyle ?? runs.first?.style {
                // The root inline box, in the block's font and line-height.
                let content = roundedContentExtent(resolveFont(root))
                let half = (cssHeight ?? content.ascent + content.descent) / 2
                above = max(above, half)
                below = max(below, half)
            }
            if !above.isFinite || !below.isFinite { above = info.ascent; below = info.descent }
            if context.writingMode != .horizontal, !centredColumn {
                let requested = cssHeight ?? 0
                let leading = max(0, requested - info.ascent - info.descent) / 2
                above = max(above, info.ascent + leading); below = max(below, info.descent + leading)
            }
            let spacing = NSMaxRange(info.range) < attributed.length ? lineSpacing : 0
            return (max(0, above + below) + spacing, above)
        }
        func makeLayoutLine(
            _ breakInfo: CoreTextLineBreaker.LineBreak,
            interval: InlineInterval,
            yTop: CGFloat,
            measuredMetrics: (height: CGFloat, baseline: CGFloat)? = nil
        ) -> LayoutLine {
            let lineRange = breakInfo.range
            let lineEnd = lineRange.location + lineRange.length
            let paragraph = context.paragraphStyle ?? runs.first?.style
            let terminal = (attributed.string as NSString).character(at: max(0, lineEnd - 1))
            let isLast = lineEnd == attributed.length || [10, 13, 0x2028, 0x2029].contains(Int(terminal))
            // A line a kept picture left short is set as a paragraph's last line is: spreading
            // its text across the room the picture's character left was the Reader app's
            // feedback #30 (2026-10-20).
            let setsAsLast = isLast || breakInfo.leftShortByKeptPicture
            let alignment = (setsAsLast ? paragraph?.textAlignLast : nil) ?? paragraph?.textAlign ?? .natural
            let shapedLine = alignment == .justified
                && !(breakInfo.leftShortByKeptPicture && paragraph?.textAlignLast != .justified)
                ? justifiedLine(breakInfo, attributed: attributed, width: interval.lineWidth,
                    forceLast: setsAsLast && paragraph?.textAlignLast == .justified,
                    reuseMeasuredLine: context.fontCache != nil)
                : breakInfo.line
            // A newly spaced line is shaped from its own substring; retain that
            // local index space in every fragment rather than mixing it with
            // paragraph/source offsets on the second and later lines.
            let shapedOffset = CTLineGetStringRange(shapedLine).location - lineRange.location
            let usedWidth = shapedLine === breakInfo.line ? breakInfo.width
                : CGFloat(CTLineGetTypographicBounds(shapedLine, nil, nil, nil)
                    - CTLineGetTrailingWhitespaceWidth(shapedLine))

            // Attribute runs intersecting this line's char range, by offset.
            var lineRuns: [LineRun] = []
            var xCursor: CGFloat = 0
            for index in runIndices(meeting: lineRange) {
                let run = runs[index]
                let runStart = runAttributedStart[index]
                let runLen = runShapedLength[index]
                let runEnd = runStart + runLen
                let intersectStart = max(lineRange.location, runStart)
                let intersectEnd = min(lineEnd, runEnd)
                guard intersectEnd > intersectStart else { continue }

                // Source range of this slice: shift by the run's source offset.
                let sliceLen: Int
                let sourceOffset: Int
                if run.decorationEdge != nil || run.isGeneratedText {
                    sliceLen = 0
                    sourceOffset = run.sourceRange.location
                } else if run.atomic != nil || run.ruby != nil || run.combined != nil || run.inlineBlock != nil {
                    sliceLen = run.sourceRange.length
                    sourceOffset = run.sourceRange.location
                } else {
                    sliceLen = intersectEnd - intersectStart
                    sourceOffset = run.sourceRange.location + max(0, intersectStart - runStart)
                }
                let sliceSource = NSRange(location: sourceOffset, length: sliceLen)

                let width: CGFloat
                if let isStart = run.decorationEdge {
                    width = edgeAdvance(run.style, isStart: isStart, context: context)
                } else if let atomic = run.atomic {
                    width = atomic.usedSize.width
                } else if let unit = run.inlineBlock {
                    width = unit.atomicInlineMetrics(verticalAlignOffset: 0).width
                } else if let ruby = measuredRuby[index] {
                    width = ruby.advance
                } else if let combined = measuredCombined[index] {
                    width = combined.em
                } else {
                    width = shapedAdvance(
                        in: shapedLine,
                        range: NSRange(location: intersectStart + shapedOffset, length: intersectEnd - intersectStart),
                        rightToLeftParagraph: rightToLeft
                    )
                }

                var laidOutRun = LineRun(
                    sourceRange: sliceSource,
                    shapedRange: NSRange(
                        location: intersectStart + shapedOffset,
                        length: intersectEnd - intersectStart + (breakInfo.generatedHyphen && intersectEnd == lineEnd ? 1 : 0)
                    ),
                    x: xCursor,
                    width: width,
                    style: run.style,
                    font: resolveFont(run.style),
                    nodeID: run.nodeID,
                    linkTarget: run.linkTarget,
                    atomic: run.atomic,
                    ruby: measuredRuby[index],
                    combined: measuredCombined[index],
                    inlineBlock: run.inlineBlock
                )
                laidOutRun.inlineDecorations = run.inlineDecorations
                laidOutRun.decorationEdge = run.decorationEdge
                if run.isGeneratedText {
                    laidOutRun.generatedText = (run.text as NSString).substring(
                        with: NSRange(location: intersectStart - runStart, length: intersectEnd - intersectStart))
                    laidOutRun.isAddedText = run.generated == .supplement
                }
                lineRuns.append(laidOutRun)
                xCursor += width
            }

            // The breaker's measured line width (≤ maxWidth) is authoritative.
            if let last = lineRuns.last, !last.isAtomicUnit, !last.isDecorationEdge {
                let clampedWidth: CGFloat
                if lineRuns.count == 1 {
                    clampedWidth = usedWidth
                } else {
                    let sumOthers = lineRuns.dropLast().reduce(CGFloat(0)) { $0 + $1.width }
                    clampedWidth = max(0, usedWidth - sumOthers)
                }
                lineRuns[lineRuns.count - 1].width = clampedWidth
            }

            // Collapsible spaces at a line's start are removed, and those at its
            // end hang where the source keeps them (CSS Text 3 §4.1.2): neither
            // takes part in aligning the line, and the start's leave no gap.
            // Measured, WKWebView iOS 27.2 (S001h): `甲乙<br/> 丙丁` starts 丙丁 at
            // the line's start; a centred `甲乙 <span>丙丁 </span><br/>` centres
            // 甲乙 丙丁, an image between spaces on its own line the image alone.
            let hangingStart = trimLineLeadingWhitespace(from: &lineRuns, line: shapedLine, sourceText: sourceText)
            // A justified line's width already leaves its trailing spaces out.
            let hangingEnd = shapedLine === breakInfo.line
                ? trimLineTrailingSpacesBeforeEdges(from: &lineRuns, line: shapedLine, sourceText: sourceText as NSString)
                    + hangingTrailingAdvance(of: lineRuns, in: shapedLine, sourceText: sourceText as NSString)
                : 0

            // The FINAL line of the whole text stream also trims trailing whitespace.
            if breakInfo.range.location + breakInfo.range.length >= attributed.length {
                trimLineTrailingWhitespace(from: &lineRuns, sourceText: sourceText,
                                           measuredIn: rightToLeft ? shapedLine : nil)
            }

            let metrics = measuredMetrics ?? lineMetrics(breakInfo)
            let height = metrics.height
            let baselineOffset = metrics.baseline
            let top = yTop
            if rightToLeft {
                mirror(&lineRuns, contentStart: hangingStart, contentWidth: usedWidth - hangingStart - hangingEnd)
            }
            let alignSlack = alignmentOffset(
                alignment: alignment,
                rightToLeft: rightToLeft,
                lineWidth: usedWidth - hangingStart - hangingEnd,
                maxWidth: interval.lineWidth
            )
            let contentX = interval.lineX + alignSlack - hangingStart
            if let root = context.paragraphStyle ?? lineRuns.first?.style {
                lineRuns = TextDecorationLayout.decorate(lineRuns, root: root, writingMode: context.writingMode,
                                                         font: resolveFont)
            }
            lineRuns = TextEmphasisLayout.mark(lineRuns, writingMode: context.writingMode, font: resolveFont,
                                               fonts: fonts)
            var line = LayoutLine(
                runs: lineRuns,
                height: height,
                ascent: breakInfo.ascent,
                descent: breakInfo.descent,
                top: top,
                baseline: yTop + baselineOffset,
                contentX: contentX,
                ctLine: shapedLine,
                inlineDecorations: decorations(
                    for: lineRuns, baseline: top + baselineOffset, context: context, rightToLeft: rightToLeft
                )
            )
            if lineRange.location == 0 {
                line.listMarkers = context.listMarkers.map { marker in
                    PlacedListMarker(
                        marker: marker,
                        floatShift: floatShift(of: marker, band: blockOffsetY + top, height: height),
                        blockShift: markerLineExtent.map { (marker.ascent + marker.descent - $0) / 2 } ?? 0)
                }
            }
            return line
        }

        let breaker = CoreTextLineBreaker(
            compressionStyle: context.writingMode.isVertical ? nil : context.cjkTypographyStyle)
        let noExclusion = context.baseInterval
        let needsPerLineIntervals = context.firstLineConstraint.isActive
            || context.floatContext?.activeFloats.isEmpty == false

        // Preserve the pre-float pipeline byte-for-byte when no exclusion is
        // active: CoreText computes the complete break list before run slicing
        // or line construction. Only float-affected boxes take the band-aware
        // incremental path below.
        if !needsPerLineIntervals, cursorSink == nil {
            // `nowrap` text holds its own breaks (`TextBreakingAttributes.noWrap`);
            // the rest of the paragraph wraps around it.
            let breaks = breaker.breakLines(
                attributed: attributed,
                maxWidth: maxWidth
            )
            var yTop: CGFloat = 0
            let lines = breaks.map { breakInfo in
                let line = makeLayoutLine(breakInfo, interval: noExclusion, yTop: yTop)
                yTop += line.height
                return line
            }
            _ = delegateBoxes
            _ = rubyDelegateBoxes
            return lines
        }

        // Capture a value, never the sink: the sink can own the entry which
        // retains this cursor, so retaining that closure would form a cycle.
        let reusesViewportLine = cursorSink != nil
        let typesetter = CTTypesetterCreateWithAttributedString(CoreTextLineBreaker.shapingText(attributed))
        let nsString = attributed.string as NSString
        let cursor = InlineLayoutCursor { state, lineBreakAttempts in
            var charIndex = state.characterIndex
            var yTop = state.y
            while charIndex < attributed.length {


            let globalY = blockOffsetY + yTop
            let lineStart = charIndex
            var queryHeight: CGFloat = 0.1
            var resolvedInterval: InlineInterval?
            var resolvedBreak: CoreTextLineBreaker.LineBreak?
            var resolvedNextIndex = lineStart
            var advancedBelowFloats = false
            var measured: (width: CGFloat, info: CoreTextLineBreaker.LineBreak, next: Int,
                           metrics: (height: CGFloat, baseline: CGFloat))?

            // The exclusion interval is a property of the ACTUAL line band,
            // not a fixed 20pt guess. Shape tentatively, expand the queried
            // band to the measured line-box height, then re-break at the final
            // interval. queryHeight only grows, so this converges instead of
            // oscillating when a tall inline image moves to the next line.
            for _ in 0..<8 {
                let baseInterval = context.baseAvailableInterval(
                    y: globalY,
                    height: queryHeight
                )

                if let fc = floatContext, baseInterval.lineWidth <= 0 {
                    let upcomingBottoms = fc.activeFloats.map(\.bottom).filter { $0 > globalY }
                    if let nextY = upcomingBottoms.min() {
                        yTop = nextY - blockOffsetY
                        advancedBelowFloats = true
                    }
                    break
                }

                let interval = state.lineCount == 0
                    ? context.firstLineConstraint.apply(to: baseInterval)
                    : baseInterval

                let effectiveMaxWidth = interval.lineWidth
                var trialIndex = lineStart
                let candidate: CoreTextLineBreaker.LineBreak
                let metrics: (height: CGFloat, baseline: CGFloat)
                if reusesViewportLine, let previous = measured, previous.width == effectiveMaxWidth {
                    // Re-query the full-height float band, but unchanged width
                    // cannot change this line's break or metrics. Keep the final
                    // interval (including x) for placement. One local candidate
                    // lives only until this line is emitted, never across edits.
                    candidate = previous.info
                    trialIndex = previous.next
                    metrics = previous.metrics
                } else {
                    lineBreakAttempts += 1
                    guard let next = breaker.breakNextLine(
                        typesetter: typesetter,
                        charIndex: &trialIndex,
                        maxWidth: effectiveMaxWidth,
                        attributed: attributed,
                        nsString: nsString,
                        total: attributed.length,
                        recordMemory: false
                    ) else { break }
                    candidate = next
                    metrics = lineMetrics(next)
                    measured = (effectiveMaxWidth, next, trialIndex, metrics)
                }

                let actualHeight = metrics.height
                if actualHeight > queryHeight + 0.001 {
                    queryHeight = actualHeight
                    continue
                }

                resolvedInterval = interval
                resolvedBreak = candidate
                resolvedNextIndex = trialIndex
                break
            }

            if advancedBelowFloats { continue }
            guard let interval = resolvedInterval, let breakInfo = resolvedBreak else { break }
            charIndex = resolvedNextIndex
            MemoryTracker.record(.ctLineRun, bytes: 192)

            let line = makeLayoutLine(breakInfo, interval: interval, yTop: yTop,
                                      measuredMetrics: reusesViewportLine ? measured?.metrics : nil)
            state.characterIndex = charIndex
            state.y = yTop + line.height
            state.lineCount += 1
            return line
            }
            return nil
        }
        if let cursorSink { cursorSink(cursor); return [] }
        var result: [LayoutLine] = []
        while let line = cursor.next() { result.append(line) }
        return result
    }



    /// A run's `text-orientation` when it is not `mixed`: the raw value of its
    /// `CSSTextOrientation` (`textAttributes`).
    static let textOrientationKey = NSAttributedString.Key("YueduTextOrientation")

    /// Sets every character of a vertical line as CSS Writing Modes 3
    /// `text-orientation` sets it: `mixed` by the pass the legacy engine runs too,
    /// `upright` stands every character, `sideways` lays every one on its side,
    /// centred on the column. The engine's own boxes (images, ruby, inline-box
    /// edges) stay upright, as they always have. The one copy for a line's text and
    /// a list marker's.
    static func applyVerticalOrientation(to attributed: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: attributed.length)
        let verticalForms = kCTVerticalFormsAttributeName as NSAttributedString.Key
        attributed.addAttribute(verticalForms, value: true, range: whole)
        disableFontKerning(in: attributed)
        alignOrientationRuns(in: attributed)
        attributed.enumerateAttribute(textOrientationKey, in: whole) { value, range, _ in
            switch orientation(value) {
            case .mixed: CJKTypography.applyOrientation(to: attributed, in: range)
            case .upright: break
            case .sideways: laySideways(attributed, in: range)
            }
        }
    }

    /// A combining mark that starts a run of another orientation than its base's (an
    /// upright span's A, then U+0301 after it) takes its base's: a character is turned
    /// whole, and each pass below walks whole characters.
    static func alignOrientationRuns(in attributed: NSMutableAttributedString) {
        let string = attributed.string as NSString
        var fixes: [(NSRange, Any?)] = []
        attributed.enumerateAttribute(textOrientationKey, in: NSRange(location: 0, length: attributed.length)) { _, range, _ in
            guard range.location > 0 else { return }
            let character = string.rangeOfComposedCharacterSequence(at: range.location)
            guard character.location < range.location else { return }
            let tail = NSRange(location: range.location, length: NSMaxRange(character) - range.location)
            fixes.append((tail, attributed.attribute(textOrientationKey, at: character.location, effectiveRange: nil)))
        }
        for (range, value) in fixes {
            if let value { attributed.addAttribute(textOrientationKey, value: value, range: range) }
            else { attributed.removeAttribute(textOrientationKey, range: range) }
        }
    }

    private static func orientation(_ value: Any?) -> CSSTextOrientation {
        (value as? String).flatMap(CSSTextOrientation.init(rawValue:)) ?? .mixed
    }

    /// Lays the characters of `range` on their side, centred on the column; the
    /// engine's own boxes (run delegates) stay upright.
    private static func laySideways(_ attributed: NSMutableAttributedString, in range: NSRange) {
        attributed.enumerateAttribute(kCTRunDelegateAttributeName as NSAttributedString.Key,
                                      in: range) { delegate, text, _ in
            guard delegate == nil else { return }
            attributed.removeAttribute(kCTVerticalFormsAttributeName as NSAttributedString.Key, range: text)
            CJKTypography.centreSideways(attributed, in: text)
        }
    }

    /// Ruby text, which stands upright throughout under `mixed` (`RubyInlineLayout`), lays
    /// its `sideways` runs on their side.
    static func laySidewaysRuns(in attributed: NSMutableAttributedString) {
        alignOrientationRuns(in: attributed)
        attributed.enumerateAttribute(textOrientationKey, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if orientation(value) == .sideways { laySideways(attributed, in: range) }
        }
    }

    /// For text measured along a horizontal line before it is set down a column (an
    /// inline-block's width, `BoxTreeBuilder`): its `upright` runs take vertical forms,
    /// whose advances are what they take down the column, an em for each Latin letter.
    static func standUprightRuns(in attributed: NSMutableAttributedString) {
        alignOrientationRuns(in: attributed)
        attributed.enumerateAttribute(textOrientationKey, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if orientation(value) == .upright {
                attributed.addAttribute(kCTVerticalFormsAttributeName as NSAttributedString.Key, value: true, range: range)
            }
        }
    }

    /// Turns the fonts' own pair kerning off, wherever the text sets no spacing of its own
    /// (letter-spacing and the punctuation pass write `.kern` too, and keep theirs).
    ///
    /// For vertical text. Hiragino Mincho kerns kana pairs: く before つ, か before 、. Core
    /// Text applies that down a column as along a line, and WKWebView does not: at 14pt its
    /// どか、 is 56px long where Core Text's is 55.07, and four kana of ruby are 37.33 where
    /// Core Text's are 37.05. A column of 28em so held a character more than WebKit's.
    /// Measured, WKWebView iOS 27.2, 草枕 and the app's fixture S021.
    static func disableFontKerning(in attributed: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: attributed.length)
        var unset: [NSRange] = []
        attributed.enumerateAttribute(.kern, in: whole) { value, range, _ in
            if value == nil { unset.append(range) }
        }
        for range in unset { attributed.addAttribute(.kern, value: 0, range: range) }
    }

    /// The fonts Core Text's cascade draws `text` in when `asked` lacks some of its characters.
    static func fallbackFonts(for asked: PlatformFont, text: String, language: Any?) -> [PlatformFont] {
        let utf16 = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        if CTFontGetGlyphsForCharacters(asked as CTFont, utf16, &glyphs, utf16.count) { return [] }
        var attributes: [NSAttributedString.Key: Any] = [.font: asked]
        attributes[kCTLanguageAttributeName as NSAttributedString.Key] = language
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            guard let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return nil }
            let fallback = font as! CTFont as PlatformFont
            return fallback.fontName == asked.fontName ? nil : fallback
        }
    }

    /// WebKit's content area of `font`: its ascent and descent each rounded
    /// up, as WebKit rounds every inline box's, after the font's own
    /// adjustments (`webKitMetrics`). A line's inline boxes and a list
    /// marker's room and place in vertical writing (design §10) are measured
    /// in it.
    static func roundedContentExtent(_ font: PlatformFont) -> (ascent: CGFloat, descent: CGFloat) {
        let metrics = webKitMetrics(font)
        return (ceil(metrics.ascent), ceil(metrics.descent))
    }

    /// The inline box of `font` at `lineHeight` about its baseline, half the
    /// leading above and half below its content area (CSS 2.1 §10.8.1);
    /// `normal` is the font's own line spacing. The one copy for struts, text
    /// and list markers. Measured, WebKit iOS 27.2 (S001 ua-q-h): a 17px span
    /// at 1.5 in a PingFang line grows it to 26.5 in Menlo (16 + 5 about a
    /// 19 + 6 strut), 26 in the system font, Hiragino Mincho and Times New
    /// Roman, 27 in Apple SD Gothic Neo and Snell Roundhand, 29 in Zapfino,
    /// and leaves it at 25.5 in Helvetica, whose ascent gains 3.
    static func halfLeadingBox(_ font: PlatformFont, lineHeight: CGFloat?) -> (above: CGFloat, below: CGFloat) {
        let (ascent, descent) = roundedContentExtent(font)
        let leading = ((lineHeight ?? webKitMetrics(font).lineSpacing) - ascent - descent) / 2
        return (ascent + leading, descent + leading)
    }

    /// `font`'s vertical metrics as WebKit takes them (`FontCoreText.cpp`,
    /// `FontBase::platformInit`): Times and Helvetica gain 15% of their height
    /// above, to match their Microsoft counterparts; the normal line spacing
    /// is the three metrics each rounded. Where iOS 27.2 differs from WebKit's
    /// source, the measurement wins: the normal line spacing adds the ascent
    /// and descent each rounded up, as the content box does, and the line gap
    /// rounded (17px PingFang SC lines are 25 apart at `normal`, the source
    /// gives 24; the system font's 22); the 15% is rounded up, not to nearest
    /// (a content box in Helvetica is 11 at 8.5px, 18 at 14, 19 at 15, 20 at
    /// 16, and Times's 19 at 16); a Hiragino face keeps its own descent, not
    /// the 3 the source gives it for marked-text underlines (Hiragino Sans is
    /// 10 at 8.5px, 11 at 10, 13 at 12, 17 at 16); and Courier, which the
    /// source lists with Times and Helvetica, keeps its own ascent (a 17px
    /// Courier box is 13 + 5, unadjusted it is 16 + 5).
    private static func webKitMetrics(_ font: PlatformFont) -> (ascent: CGFloat, descent: CGFloat, lineSpacing: CGFloat) {
        let ctFont = font as CTFont
        var ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let lineGap = CTFontGetLeading(ctFont)
        let family = CTFontCopyFamilyName(ctFont) as String
        if ["times", "helvetica"].contains(family.lowercased()) {
            ascent += ((ascent + descent) * 0.15).rounded(.up)
        }
        let lineSpacing = ascent.rounded(.up) + descent.rounded(.up) + lineGap.rounded()
        return (ascent, descent, lineSpacing)
    }

    /// How far left floats placed before `marker`'s list item reach into the
    /// item's content box across the line band at `band`.
    private static func floatShift(of marker: ListMarker, band: CGFloat, height: CGFloat) -> CGFloat {
        guard let before = marker.listItem.floatsBeforeListItem, !before.floats.isEmpty else { return 0 }
        let context = FloatContext(containerWidth: 0)
        for float in before.floats { context.restore(float) }
        return context.availableInterval(y: band, height: height, inlineRange: before.inlineRange).leftIntrusion
    }

    /// Removes leading whitespace from the first run of a line when the run's
    /// whitespace mode collapses spaces (normal/nowrap/preLine), and returns
    /// its advance in `line`, which the line's start leaves out.
    ///
    /// An inline box's start edge is no content: spaces after a box that opens the line
    /// are at its start too, and its margin, padding and border stay there. Each edge
    /// moves right by the advance removed after it, so shifting the line back by all that
    /// was removed puts it where the spaces before it end: at the line's start, with the
    /// text right after it.
    private static func trimLineLeadingWhitespace(from runs: inout [LineRun], line: CTLine, sourceText: String) -> CGFloat {
        var edges: [(index: Int, removedBeforeIt: CGFloat)] = []
        let removed = trimLeadingWhitespace(from: &runs, edges: &edges, line: line, sourceText: sourceText)
        for edge in edges { runs[edge.index].x += removed - edge.removedBeforeIt }
        return removed
    }

    /// What the whitespace trims read of a run. A `LineRun` is kilobytes, which an
    /// unoptimized build copies at each read and, on CI's toolchain (Xcode 16.4), keeps
    /// apart on the stack: the trims took 150 KB each that way, below the line making on
    /// the deepest path of every paragraph, and two tables in one another overflowed
    /// `NestingStackTests`. The trims read these few words and change runs in place.
    private struct TrimFacts {
        let sourceRange: NSRange
        let shapedRange: NSRange?
        let width: CGFloat
        let isDecorationEdge: Bool
        let isAtomicUnit: Bool
        /// `white-space` collapses spaces: `normal`, `nowrap` or `pre-line`.
        let collapsesSpaces: Bool
        let font: PlatformFont
    }

    @inline(never)
    private static func trimFacts(_ runs: [LineRun], _ index: Int) -> TrimFacts {
        let run = runs[index]
        let mode = run.style.whiteSpace
        return TrimFacts(sourceRange: run.sourceRange, shapedRange: run.shapedRange, width: run.width,
                         isDecorationEdge: run.isDecorationEdge, isAtomicUnit: run.isAtomicUnit,
                         collapsesSpaces: mode == .normal || mode == .nowrap || mode == .preLine,
                         font: run.font)
    }

    private static func trimLeadingWhitespace(from runs: inout [LineRun], edges: inout [(index: Int, removedBeforeIt: CGFloat)],
                                              line: CTLine, sourceText: String) -> CGFloat {
        let ns = sourceText as NSString
        var removed: CGFloat = 0
        var next = 0
        while next < runs.count {
            let first = trimFacts(runs, next)
            if first.isDecorationEdge { edges.append((next, removed)); next += 1; continue }
            if first.isAtomicUnit { return removed }
            guard first.collapsesSpaces else { return removed }
            guard first.sourceRange.location >= 0,
                  first.sourceRange.location + first.sourceRange.length <= ns.length else { return removed }
            var advance = 0
            while advance < first.sourceRange.length {
                let c = ns.character(at: first.sourceRange.location + advance)
                if c == 0x20 || c == 0x09 { advance += 1 } else { break }
            }
            guard advance > 0 else { return removed }
            let spaceWidth: CGFloat = first.shapedRange.map {
                shapedAdvance(in: line, range: NSRange(location: $0.location, length: advance))
            } ?? {
                let space = NSAttributedString(string: String(repeating: " ", count: advance),
                                               attributes: [.font: first.font])
                let spaceLine = CTLineCreateWithAttributedString(space)
                return CTLineGetTypographicBounds(spaceLine, nil, nil, nil)
            }()
            if first.sourceRange.length - advance > 0 {
                runs[next].dropLeading(advance, advance: spaceWidth)
                return removed + spaceWidth
            }
            // The first run was entirely whitespace: drop it and re-check.
            removed += first.width
            runs.remove(at: next)
        }
        return removed
    }

    /// Removes the collapsible spaces that end a line before inline boxes end on it, and
    /// returns their advance in `line`. Those boxes' end edges (margin, padding, border) move
    /// back by it, so a box ends at its text. Measured, WKWebView iOS 27.2 (S024): a centred
    /// `<span style="padding-right: 20px">centred </span>` is "centred" and 20pt of padding,
    /// centred as one, where the space it ends with stayed inside the padding and left the
    /// line half a space off centre; `<img/> </span><br/>` with a margin did the same to a
    /// chapter title's picture. Spaces with no box ending after them are left to hang.
    private static func trimLineTrailingSpacesBeforeEdges(from runs: inout [LineRun], line: CTLine,
                                                          sourceText ns: NSString) -> CGFloat {
        // The runs after spaces: the boxes' end edges, and the forced break that ends the
        // line, which takes no room. Each moves back by the spaces removed before it, the
        // advance removed in all less what had been when the walk back reached it.
        var after: [(index: Int, removedAfterIt: CGFloat)] = []
        var sawEdge = false
        var removed: CGFloat = 0
        var index = runs.count - 1
        func isForcedBreak(_ c: unichar) -> Bool { [10, 13, 0x2028, 0x2029].contains(Int(c)) }
        while index >= 0 {
            let run = trimFacts(runs, index)
            if run.isDecorationEdge {
                after.append((index, removed)); sawEdge = true; index -= 1; continue
            }
            guard !run.isAtomicUnit, run.collapsesSpaces,
                  run.sourceRange.location >= 0, NSMaxRange(run.sourceRange) <= ns.length else { break }
            let range = run.sourceRange
            if range.length > 0, run.width == 0,
               (0..<range.length).allSatisfy({ isForcedBreak(ns.character(at: range.location + $0)) }) {
                after.append((index, removed)); index -= 1; continue
            }
            guard sawEdge else { break }
            var start = range.length
            while start > 0, [0x20, 0x09].contains(ns.character(at: range.location + start - 1)) { start -= 1 }
            let count = range.length - start
            guard count > 0 else { break }
            let advance = run.shapedRange.map {
                shapedAdvance(in: line, range: NSRange(location: $0.location + start, length: count))
            } ?? run.width * CGFloat(count) / CGFloat(max(range.length, 1))
            if start == 0 {
                // Spaces only: the run goes, and the runs after it come one place forward.
                removed += run.width
                runs.remove(at: index)
                after = after.map { ($0.index - 1, $0.removedAfterIt) }
                index -= 1
                continue
            }
            runs[index].dropTrailing(count, advance: advance)
            removed += advance
            break
        }
        guard removed > 0 else { return 0 }
        for moved in after { runs[moved.index].x -= removed - moved.removedAfterIt }
        return removed
    }

    /// The advance in `line` of the collapsible spaces that end it, before the
    /// forced break that ends it if one does: they hang (CSS Text 3 §4.1.2).
    /// Spaces the breaker left out of `line` add nothing.
    private static func hangingTrailingAdvance(of runs: [LineRun], in line: CTLine, sourceText ns: NSString) -> CGFloat {
        var advance: CGFloat = 0
        var atLineEnd = true
        for run in runs.reversed() {
            if run.isDecorationEdge, run.width == 0 { continue }
            let mode = run.style.whiteSpace
            guard !run.isAtomicUnit, !run.isDecorationEdge, let shaped = run.shapedRange,
                  mode == .normal || mode == .nowrap || mode == .preLine,
                  run.sourceRange.location >= 0, NSMaxRange(run.sourceRange) <= ns.length else { return advance }
            var end = run.sourceRange.length
            if atLineEnd {
                while end > 0, [10, 13, 0x2028, 0x2029].contains(Int(ns.character(at: run.sourceRange.location + end - 1))) {
                    end -= 1
                }
                atLineEnd = false
            }
            var start = end
            while start > 0, [0x20, 0x09].contains(ns.character(at: run.sourceRange.location + start - 1)) { start -= 1 }
            advance += shapedAdvance(in: line, range: NSRange(location: shaped.location + start, length: end - start))
            if start > 0 { return advance }
        }
        return advance
    }

    /// Removes trailing whitespace from the last run of a line for collapsing whitespace modes.
    /// `line`, for a right-to-left line: the spaces' advance leaves the run with them, as the
    /// run's width places its text from the right (`mirror`). A left-to-right run keeps it.
    private static func trimLineTrailingWhitespace(from runs: inout [LineRun], sourceText: String,
                                                   measuredIn line: CTLine? = nil) {
        guard !runs.isEmpty else { return }
        let last = trimFacts(runs, runs.count - 1)
        guard !last.isAtomicUnit, last.collapsesSpaces else { return }
        let ns = sourceText as NSString
        guard last.sourceRange.location >= 0,
              last.sourceRange.location + last.sourceRange.length <= ns.length else { return }
        var tail = 0
        while tail < last.sourceRange.length {
            let c = ns.character(at: last.sourceRange.location + last.sourceRange.length - 1 - tail)
            if c == 0x20 || c == 0x09 { tail += 1 } else { break }
        }
        guard tail > 0 else { return }
        if last.sourceRange.length - tail > 0 {
            let kept = last.sourceRange.length - tail
            let advance = line.map {
                shapedAdvance(in: $0, range: NSRange(location: (last.shapedRange ?? last.sourceRange).location + kept,
                                                     length: tail), rightToLeftParagraph: true)
            } ?? 0
            runs[runs.count - 1].dropTrailing(tail, advance: advance)
        } else {
            runs.removeLast()
        }
    }

    /// Measure the retained line instead of reshaping each DOM slice. A slice
    /// can end inside a kerned pair or ligature; standalone shaping loses that
    /// context and shifts every following fragment away from its drawn glyphs.
    /// Whether `run` draws nothing for the characters in `indices`: none of its glyphs
    /// for them advances.
    @inline(never)
    private static func drawsNothing(_ run: CTRun, in indices: Range<Int>) -> Bool {
        let count = CTRunGetGlyphCount(run)
        guard count > 0, !indices.isEmpty else { return false }
        var stringIndices = [CFIndex](repeating: 0, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &stringIndices)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
        for glyph in 0..<count where indices.contains(stringIndices[glyph]) && advances[glyph].width != 0 {
            return false
        }
        return true
    }

    private static func shapedAdvance(in line: CTLine, range: NSRange,
                                      rightToLeftParagraph: Bool = false) -> CGFloat {
        var advance: CGFloat = 0
        // Where each run starts along the line: the runs come in visual order,
        // each as wide as its typographic bounds. Not the first glyph's
        // position: a vertical run keeps its positions in the rotated glyph
        // space, where the first is (-em/2, …), which put half an em into the
        // first slice of a run split by an element boundary (S001 ua-all-v:
        // `丙一<u>底線文字</u>` placed the underlined text 8.5 late).
        var runStart: CGFloat = 0
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let rawRange = CTRunGetStringRange(run)
            let runRange = NSRange(location: rawRange.location, length: rawRange.length)
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            defer { runStart += width }
            let part = NSIntersectionRange(range, runRange)
            guard part.length > 0, CTRunGetGlyphCount(run) > 0 else { continue }
            if part == runRange {
                advance += width
                continue
            }
            let rtl = CTRunGetStatus(run).contains(.rightToLeft)
            func offset(at index: Int) -> CGFloat {
                // A bidi boundary has two caret offsets. The run's own edges
                // select its affinity; interior indices retain ligature carets.
                // In a right-to-left paragraph, an index with nothing drawn
                // between it and an edge of the run is that edge: the word joiner
                // that ties an inline box's edge to its text sits inside the
                // text's run, and CoreText puts the caret before it on the run's
                // far side (`<p dir=rtl><span style="padding-left:30px">ab</span>`
                // measured `ab` 0 wide). A left-to-right paragraph keeps the
                // caret: a collapsed space draws nothing there, and the caret
                // splits the justification around it as WebKit does.
                if index == runRange.location
                    || (rightToLeftParagraph && drawsNothing(run, in: runRange.location..<index)) {
                    return runStart + (rtl ? width : 0)
                }
                if index == NSMaxRange(runRange)
                    || (rightToLeftParagraph && drawsNothing(run, in: index..<NSMaxRange(runRange))) {
                    return runStart + (rtl ? 0 : width)
                }
                return GlyphBoundary.offset(line, at: index)
            }
            advance += abs(offset(at: NSMaxRange(part)) - offset(at: part.location))
        }
        return advance
    }

    /// Match the reader's horizontal policy: paragraph tails and hard breaks
    /// stay natural; ordinary wrapped lines expand through interword/CJK gaps.
    /// Only add kern. CoreText's built-in justification also compresses CJK
    /// punctuation, which can overlap adjacent marks even while expanding a line.
    private static func justifiedLine(
        _ info: CoreTextLineBreaker.LineBreak,
        attributed: NSAttributedString,
        width: CGFloat,
        forceLast: Bool = false,
        reuseMeasuredLine: Bool = false
    ) -> CTLine {
        let end = NSMaxRange(info.range)
        guard (end < attributed.length || forceLast), width > 0, width.isFinite else { return info.line }
        let slice = NSMutableAttributedString(attributedString: info.presentation ?? CoreTextLineBreaker.shapingText(attributed.attributedSubstring(from: info.range)))
        let text = slice.string as NSString
        guard text.length > 1 else { return info.line }
        let terminal = text.character(at: text.length - 1)
        guard forceLast || (terminal != 0x0A && terminal != 0x0D && terminal != 0x2028 && terminal != 0x2029) else { return info.line }
        var clusters: [NSRange] = []
        var index = 0
        while index < text.length {
            let cluster = text.rangeOfComposedCharacterSequence(at: index)
            clusters.append(cluster)
            index = NSMaxRange(cluster)
        }
        while let last = clusters.last,
              text.substring(with: last).allSatisfy({ $0.isWhitespace }) {
            clusters.removeLast()
        }
        guard clusters.count > 1, let last = clusters.last else { return info.line }
        var removesKern = false
        slice.enumerateAttribute(.kern, in: last) { value, _, _ in
            if value != nil { removesKern = true }
        }
        slice.removeAttribute(.kern, range: last)
        let measuredRange = CTLineGetStringRange(info.line)
        // The viewport breaker already shaped this exact range. When removing
        // terminal kern changes no attributes, reuse its natural measurement
        // instead of shaping the same line a second time before justification.
        // Generated/soft hyphens and extended source-only whitespace can have
        // different presentation ranges; retain the existing measurement there.
        let sameRange = reuseMeasuredLine && !removesKern && info.presentation == nil
            && measuredRange.location == info.range.location && measuredRange.length == info.range.length
        // A typesetter resolves bidi in the whole paragraph; the existing
        // substring measurement resolves it in isolation. RTL runs can therefore
        // have a different natural width even with the same source range.
        let canReuse = sameRange && !(CTLineGetGlyphRuns(info.line) as! [CTRun]).contains {
            CTRunGetStatus($0).contains(.rightToLeft)
        }
        let natural = canReuse ? info.line : CTLineCreateWithAttributedString(slice)
        let naturalWidth = CGFloat(CTLineGetTypographicBounds(natural, nil, nil, nil)
            - CTLineGetTrailingWhitespaceWidth(natural))
        let residual = width - naturalWidth
        guard residual > 0.5 else { return info.line }
        let gaps = Array(clusters.dropLast())
        let spaces = gaps.filter { text.substring(with: $0) == " " }
        let targets: [NSRange]
        if !spaces.isEmpty {
            targets = spaces
        } else {
            // Classify each grapheme once. Neighbouring gaps share a grapheme;
            // repeatedly slicing both sides and concatenating the pair caused
            // avoidable String/CFString work during new viewport layout.
            let properties = clusters.map { range in
                let scalars = text.substring(with: range).unicodeScalars
                let separable = !scalars.contains {
                    CharacterSet.punctuationCharacters.contains($0)
                        || CharacterSet.whitespacesAndNewlines.contains($0)
                        || $0.value == 0xFFFC || $0.value == 0x2060
                }
                let cjk = scalars.contains {
                    (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                        || (0x20000...0x323AF).contains($0.value) || (0x3040...0x30FF).contains($0.value)
                        || (0xAC00...0xD7AF).contains($0.value)
                }
                return (separable: separable, cjk: cjk)
            }
            targets = gaps.indices.compactMap { i in
                let a = properties[i], b = properties[i + 1]
                return a.separable && b.separable && (a.cjk || b.cjk) ? clusters[i] : nil
            }
        }
        guard !targets.isEmpty else { return info.line }
        let extra = residual / CGFloat(targets.count)
        for cluster in targets {
            let kerned = kernedPart(of: cluster, in: text)
            let existing = (slice.attribute(.kern, at: kerned.location, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
            slice.addAttribute(.kern, value: CGFloat(existing) + extra, range: kerned)
        }
        return CTLineCreateWithAttributedString(slice)
    }

    /// The part of a character that a kern after it goes on: all of it. An attribute that
    /// changes inside a character splits it, and each part is shaped alone: with the kern on
    /// the second half of its surrogate pair, 𠮷 (U+20BB7) drew as two missing glyphs. On the
    /// whole of it Core Text adds the kern once, a surrogate pair, a variation or emoji
    /// sequence and a letter with its marks alike (measured, iOS 18.5 and 27.2).
    ///
    /// Half-width ｶﾞ is one character of two glyphs, each with an advance, and would take the
    /// kern twice: only its mark is kerned, which splits nothing.
    private static func kernedPart(of character: NSRange, in text: NSString) -> NSRange {
        let end = NSMaxRange(character) - 1
        guard character.length > 1, [0xFF9E, 0xFF9F].contains(text.character(at: end)) else { return character }
        return NSRange(location: end, length: 1)
    }

    private static func resolvedPadding(_ length: CSSLength, style: ComputedStyle, context: InlineFormattingContext) -> CGFloat {
        max(0, CSSLengthResolver.resolve(length, emBase: style.fontSize,
            remBase: context.rootFontSize, percentBase: context.containingInlineSize) ?? 0)
    }

    private static func edgeAdvance(_ style: ComputedStyle, isStart: Bool, context: InlineFormattingContext) -> CGFloat {
        edgeAdvance(style, isStart: isStart, rootFontSize: context.rootFontSize, percentBase: context.containingInlineSize)
    }

    /// The room an inline box's start or end takes on its line: margin, border and padding
    /// on that side. A negative margin counts as zero: pulling the text back is not supported.
    static func edgeAdvance(_ style: ComputedStyle, isStart: Bool, rootFontSize: CGFloat, percentBase: CGFloat) -> CGFloat {
        let left = edgeIsLeft(style, isStart: isStart)
        return inlineMargin(left ? style.marginLeft : style.marginRight, style: style,
                            rootFontSize: rootFontSize, percentBase: percentBase)
            + max(0, CSSLengthResolver.resolve(left ? style.paddingLeft : style.paddingRight, emBase: style.fontSize,
                                               remBase: rootFontSize, percentBase: percentBase) ?? 0)
            + (left ? style.borderLeftWidth : style.borderRightWidth)
    }

    /// The side an inline box's start or end edge stands on: its paragraph's start, where
    /// the line's runs start (`mirror`), is the right of a right-to-left block. An inline box
    /// opens no bidi embedding, so its own direction does not move its edges.
    @inline(never)
    static func edgeIsLeft(_ style: ComputedStyle, isStart: Bool) -> Bool {
        isStart != style.paragraphIsRightToLeft
    }

    /// An inline box's used horizontal margin: `auto` is zero (CSS 2.1 §10.3.1), and so is a
    /// negative one (not supported).
    static func inlineMargin(_ margin: CSSLength, style: ComputedStyle, rootFontSize: CGFloat, percentBase: CGFloat) -> CGFloat {
        max(0, CSSLengthResolver.resolve(margin, emBase: style.fontSize, remBase: rootFontSize, percentBase: percentBase) ?? 0)
    }

    /// A run as the intrinsic-size measurements see it: an inline box's edge is the room it
    /// takes, not the advance of its placeholder characters.
    static func measuredText(
        of run: InlineRun, rootFontSize: CGFloat, percentBase: CGFloat,
        resolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)?
    ) -> NSAttributedString {
        if let isStart = run.decorationEdge {
            return placeholder(width: edgeAdvance(run.style, isStart: isStart, rootFontSize: rootFontSize, percentBase: percentBase))
        }
        // As it is shaped: a box of no size, which CJK spacing reads as a box, not as text.
        if run.zeroWidthLead == .hidden {
            return placeholder(width: 0)
        }
        return plainText(of: run, attributes: textAttributes(for: run.style, resolver: resolver))
    }

    /// Keeps each inline picture the client added (`BrowserAddedContent`) on the line of the
    /// character before it, so that a badge after a paragraph's last character never starts a
    /// line alone. Both carry `noWrap`: a line with no room for the picture takes that
    /// character down with it, as the Reader app's own engine did (`textSizedImageGlue`), in
    /// vertical text too. They also carry `keepsWithText`, the picture's offset here, with which
    /// the breaker shortens a horizontal line's punctuation to keep them up instead
    /// (`CoreTextLineBreaker.keptPictureBreak`).
    ///
    /// The character before is the last one before the picture that takes room on the line: an
    /// inline box's edges, hidden characters and spaces between them go with it, as do the edges
    /// that close after the picture. An atomic unit there (a picture of the book, ruby, a 縦中横
    /// cell, an inline-block) is kept whole. A character of a word with no break inside it
    /// (`Hello`, `end.`, `2026`) brings its whole word, so the word is never split to keep the
    /// picture. After a forced break nothing is kept: the picture starts its line. Pictures added
    /// one after another are one stretch with the text before the first.
    ///
    /// `keepsWithText` holds where the picture's own part of the stretch starts: the picture, or
    /// the first edge of the inline boxes it opens in, which go to a line with it.
    @inline(never)
    static func keepAddedPicturesWithText(in attributed: NSMutableAttributedString, runs: [InlineRun],
                                          starts: [Int], lengths: [Int]) {
        let string = attributed.string as NSString
        // Each added picture's stretch so far: where its kept text starts, where its own part does.
        var stretches: [Int: (kept: Int, own: Int)] = [:]
        // Indices, not copies: an `InlineRun` carries its whole style.
        for index in runs.indices where runs[index].atomic != nil && runs[index].sourceRange.length == 0 {
            var own = starts[index]
            var opening = index - 1
            while opening >= 0, runs[opening].decorationEdge == true {
                own = starts[opening]
                opening -= 1
            }
            var kept: Int?
            var keptRun = 0
            var previous = index - 1
            search: while previous >= 0 {
                if runs[previous].isHardBreak { break }
                if runs[previous].decorationEdge != nil || runs[previous].zeroWidthLead == .hidden {
                    previous -= 1
                    continue
                }
                if runs[previous].isAtomicUnit {
                    if let stretch = stretches[previous] {
                        (kept, own) = (stretch.kept, stretch.own)
                    } else {
                        kept = starts[previous]
                    }
                    keptRun = previous
                    break
                }
                var end = starts[previous] + lengths[previous]
                while end > starts[previous] {
                    switch string.character(at: end - 1) {
                    case 0x0A, 0x0D, 0x2028, 0x2029:
                        break search
                    case 0x20, 0x09, 0x200B:
                        end -= 1
                    default:
                        kept = string.rangeOfComposedCharacterSequence(at: end - 1).location
                        keptRun = previous
                        break search
                    }
                }
                previous -= 1
            }
            guard var kept else { continue }
            if !runs[keptRun].isAtomicUnit, Self.isInWord(string.character(at: kept)) {
                // Back to the word's first character, through the edges of inline boxes in it.
                var run = keptRun
                word: while true {
                    while kept > starts[run], Self.isInWord(string.character(at: kept - 1)) { kept -= 1 }
                    guard kept == starts[run] else { break }
                    var before = run - 1
                    while before >= 0, runs[before].decorationEdge != nil { before -= 1 }
                    guard before >= 0, !runs[before].isHardBreak, !runs[before].isAtomicUnit,
                          runs[before].zeroWidthLead != .hidden, lengths[before] > 0,
                          Self.isInWord(string.character(at: starts[before] + lengths[before] - 1))
                    else { break word }
                    kept = starts[before] + lengths[before]
                    run = before
                }
            }
            var stretchEnd = starts[index] + lengths[index]
            var next = index + 1
            while next < runs.count, runs[next].decorationEdge == false {
                stretchEnd = starts[next] + lengths[next]
                next += 1
            }
            stretches[index] = (kept, own)
            attributed.addAttributes([TextBreakingAttributes.noWrap: true,
                                      TextBreakingAttributes.keepsWithText: own],
                                     range: NSRange(location: kept, length: stretchEnd - kept))
        }
    }

    /// A unit of a word with no line break opportunity inside it: anything below the CJK blocks
    /// but spaces and dashes, after which a line may break.
    private static func isInWord(_ unit: unichar) -> Bool {
        switch unit {
        case 0x09, 0x0A, 0x0D, 0x20, 0x2D, 0x200B, 0x2010, 0x2013, 0x2014, 0x2028, 0x2029: false
        default: unit < 0x2E80
        }
    }

    /// Marks the U+FFFC a hidden character is shaped as (`InlineRun.ZeroWidthLead.hidden`), which
    /// a display item draws in place of the character (`DisplayTextItem.attributedText`).
    static let hiddenCharacter = NSAttributedString.Key("YDHiddenCharacter")

    /// The text a run that is plain text is shaped and measured from: the chapter's styled
    /// snapshot once the reader's text styling has run, else its own text in `attributes`; a
    /// collapsed leading space as U+200B.
    static func plainText(of run: InlineRun, attributes: @autoclosure () -> [NSAttributedString.Key: Any])
        -> NSAttributedString {
        let text: NSAttributedString
        if let source = run.attributedSource, !run.isGeneratedText {
            text = source.attributedSubstring(from: run.sourceRange)
        } else {
            text = NSAttributedString(string: run.text, attributes: attributes())
        }
        guard run.zeroWidthLead == .collapsedSpace, text.length > 0 else { return text }
        let collapsed = NSMutableAttributedString(attributedString: text)
        collapsed.replaceCharacters(in: NSRange(location: 0, length: 1), with: "\u{200B}")
        return collapsed
    }

    private static func decorations(for runs: [LineRun], baseline: CGFloat, context: InlineFormattingContext,
                                    rightToLeft: Bool) -> [InlineLineDecoration] {
        var owners: [InlineDecoration] = []
        for run in runs {
            for owner in run.inlineDecorations where !owners.contains(where: { $0.nodeID == owner.nodeID }) {
                owners.append(owner)
            }
        }
        return owners.compactMap { owner in
            let owned = runs.filter { $0.inlineDecorations.contains { $0.nodeID == owner.nodeID } }
            guard let first = owned.first, let last = owned.last else { return nil }
            let style = owner.style
            let font = resolvedFont(for: style, resolver: context.fontResolver)
            let top = resolvedPadding(style.paddingTop, style: style, context: context) + style.borderTopWidth
            let bottom = resolvedPadding(style.paddingBottom, style: style, context: context) + style.borderBottomWidth
            // The box's own edges hold its margins, which paint nothing. A right-to-left
            // line's runs run from the right: its last run is the box's left.
            let opens = first.sourceRange.location == owner.sourceRange.location
            let closes = NSMaxRange(last.sourceRange) == NSMaxRange(owner.sourceRange)
            if rightToLeft {
                return rightToLeftDecoration(owner, first: first, last: last, opens: opens, closes: closes,
                                             top: baseline - font.ascender - top,
                                             height: font.ascender - font.descender + top + bottom, context: context)
            }
            let start = first.x + (first.decorationEdge == true && first.nodeID == owner.nodeID
                    ? resolvedPadding(style.marginLeft, style: style, context: context) : 0)
            let end = last.x + last.width - (last.decorationEdge == false && last.nodeID == owner.nodeID
                    ? resolvedPadding(style.marginRight, style: style, context: context) : 0)
            return InlineLineDecoration(
                rect: CGRect(x: start, y: baseline - font.ascender - top,
                    width: max(0, end - start),
                    height: font.ascender - font.descender + top + bottom),
                owner: owner,
                paintsStartEdge: opens,
                paintsEndEdge: closes
            )
        }
    }

    /// A right-to-left box's piece of a line: its first run at the right, its last at the left,
    /// each edge less the margin it holds. Its left border is its end's (`paintsStartEdge`
    /// names the left, as the painter reads it), its right border its start's.
    @inline(never)
    private static func rightToLeftDecoration(
        _ owner: InlineDecoration, first: LineRun, last: LineRun, opens: Bool, closes: Bool,
        top: CGFloat, height: CGFloat, context: InlineFormattingContext
    ) -> InlineLineDecoration {
        let style = owner.style
        let left = last.x + (last.decorationEdge == false && last.nodeID == owner.nodeID
            ? resolvedPadding(style.marginLeft, style: style, context: context) : 0)
        let right = first.x + first.width - (first.decorationEdge == true && first.nodeID == owner.nodeID
            ? resolvedPadding(style.marginRight, style: style, context: context) : 0)
        return InlineLineDecoration(rect: CGRect(x: left, y: top, width: max(0, right - left), height: height),
                                    owner: owner, paintsStartEdge: closes, paintsEndEdge: opens)
    }

    /// `.natural` is the line's start, as is a justified line that is not stretched (a
    /// paragraph's last line, a line before a forced break): the right in a right-to-left
    /// block.
    private static func alignmentOffset(alignment: NSTextAlignment, rightToLeft: Bool,
                                        lineWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        // A line too long for its box is start-aligned and overflows its end (CSS Text 3
        // §7.1): a right-to-left line keeps its right edge and runs out past the left.
        if rightToLeft && lineWidth > maxWidth { return maxWidth - lineWidth }
        let slack = max(0, maxWidth - lineWidth)
        switch alignment {
        case .center: return slack / 2
        case .right: return slack
        case .natural, .justified: return rightToLeft ? slack : 0
        default: return 0
        }
    }

    /// The block's direction sets its lines' (`ComputedStyle.isRightToLeft`). Horizontal
    /// writing only: a vertical line's direction is its writing mode's. Out of
    /// `layoutLines`, whose frame holds no style of its own for this.
    @inline(never)
    private static func paragraphIsRightToLeft(_ context: InlineFormattingContext, _ runs: [InlineRun]) -> Bool {
        guard context.writingMode == .horizontal else { return false }
        if let style = context.paragraphStyle { return style.isRightToLeft }
        return runs.first?.style.paragraphIsRightToLeft ?? false
    }

    /// Core Text lays a paragraph out in the base direction its paragraph style names, or
    /// the one its first strong character gives: a right-to-left block names it, so a line
    /// that starts with Latin letters or digits still reads from the right, and so does
    /// each piece of it drawn alone (`DisplayTextItem.attributedText` keeps the attribute).
    @inline(never)
    static func setRightToLeftBase(of attributed: NSMutableAttributedString) {
        var pieces: [(NSRange, NSParagraphStyle?)] = []
        attributed.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            pieces.append((range, value as? NSParagraphStyle))
        }
        for (range, existing) in pieces {
            let paragraph = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            paragraph.baseWritingDirection = .rightToLeft
            attributed.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
    }

    /// A right-to-left line: its runs, laid out from the left in logical order, run from
    /// the right. The content between the spaces that hang at each end keeps its place, so
    /// the alignment that follows treats it as in a left-to-right line; the start's spaces
    /// end up past its right end and the end's past its left. Runs hold one direction's
    /// text each in order; a left-to-right phrase that spans several runs is laid out run
    /// by run from the right (inline bidi reordering is not supported).
    @inline(never)
    private static func mirror(_ runs: inout [LineRun], contentStart: CGFloat, contentWidth: CGFloat) {
        let axis = 2 * contentStart + contentWidth
        for index in runs.indices {
            let width = runs[index].width
            runs[index].x = axis - runs[index].x - width
        }
    }

    /// An inline box's edge as it is shaped. U+FFFC holds its margin, border and padding; a
    /// word joiner (U+2060) ties it to the box's own text so it never stands alone on a line.
    /// U+FFFC is a break opportunity on its other side as well, so that side is joined too
    /// when the text on either side of the edge has none between them: `foo<span>bar</span>`
    /// is one word whatever the span's margin. Whitespace, CJK text, a dash, a picture or
    /// an inline-block beside the edge keep the opportunity.
    private static func shapedEdge(at index: Int, in runs: [InlineRun]) -> String {
        let isStart = runs[index].decorationEdge == true
        /// The text next to the edge's run of edges: `nil` at the paragraph's end, or where
        /// a line may break anyway.
        func neighbour(_ step: Int) -> Character? {
            var cursor = index + step
            while runs.indices.contains(cursor) {
                let run = runs[cursor]
                cursor += step
                if run.decorationEdge != nil { continue }
                if run.isHardBreak || run.isAtomicUnit { return nil }
                let text = run.shapedText
                guard let character = step < 0 ? text.last : text.first else { continue }
                return character
            }
            return nil
        }
        func opensBreak(_ character: Character) -> Bool {
            character.isWhitespace || character == "\u{200B}" || character.breaksOnEitherSide
        }
        let joined: Bool
        if let before = neighbour(-1), let after = neighbour(1) {
            joined = !opensBreak(before) && !opensBreak(after) && !"-\u{2010}\u{2013}\u{2014}".contains(before)
        } else {
            joined = false
        }
        switch (isStart, joined) {
        case (_, true): return "\u{2060}\u{FFFC}\u{2060}"
        case (true, false): return "\u{FFFC}\u{2060}"
        case (false, false): return "\u{2060}\u{FFFC}"
        }
    }

    private static func shapedLength(of run: InlineRun) -> Int {
        run.isAtomicUnit ? 1 : (run.text as NSString).length
    }

    static func resolvedFont(
        for style: ComputedStyle,
        resolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil
    ) -> PlatformFont {
        let weight = style.configBold ? max(700, style.fontWeight) : style.fontWeight
        let resolved = resolver?(style.fontFamilies, weight, style.isItalic, style.fontSize)
        // No family that resolves: the system font, as in the legacy engine. CJK text
        // gets its language's font from `CJKTypography.applyFonts`.
        let base = resolved
            ?? style.fontFamilies.compactMap { installedFont(family: $0, size: style.fontSize, language: style.language) }.first
            ?? PlatformFont.systemFont(ofSize: style.fontSize)
        var font = base
        if style.fontWeight >= 600 || style.configBold {
            font = FontTraits.boldVersion(of: font, size: style.fontSize)
        }
        font = ReaderFontCascade.preservingPrimary(
            font, size: style.fontSize, isBoldRequested: weight >= 600
        )
        if style.isItalic, !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
            var traits = font.fontDescriptor.symbolicTraits
            traits.insert(.traitItalic)
            if let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(traits),
               descriptor.symbolicTraits.contains(.traitItalic) {
                font = PlatformFont.resolving(descriptor, size: style.fontSize)
            } else {
                // CJK and regular-only embedded families have no italic face.
                // Use the shared oblique transform until these fonts expose a
                // native italic variant; keep the already-resolved bold face.
                font = FontTraits.synthesizedObliqueFont(from: font)
            }
        }
        return font
    }

    /// One `font-family` entry as an installed font: a generic family as
    /// WebKit picks it for the content language (`GenericFontFamily`), any
    /// other name as the face it names.
    static func installedFont(family: String, size: CGFloat, language: String?) -> PlatformFont? {
        GenericFontFamily.isGeneric(family)
            ? GenericFontFamily.font(named: family, language: language, size: size)
            : PlatformFont(name: family, size: size)
    }

    static func textAttributes(
        for style: ComputedStyle,
        resolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil,
        font preparedFont: PlatformFont? = nil
    ) -> [NSAttributedString.Key: Any] {
        let font = preparedFont ?? resolvedFont(for: style, resolver: resolver)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: style.color ?? PlatformColor.black,
            TextBreakingAttributes.hyphens: style.hyphens,
            TextBreakingAttributes.emergency: style.overflowWrap != "normal" || style.wordBreak == "break-all" || style.wordBreak == "break-word",
        ]
        if style.whiteSpace == .nowrap {
            attributes[TextBreakingAttributes.noWrap] = true
        }
        if style.textOrientation != .mixed {
            attributes[textOrientationKey] = style.textOrientation.rawValue
        }
        if let language = style.language {
            attributes[TextBreakingAttributes.language] = language
            attributes[kCTLanguageAttributeName as NSAttributedString.Key] = language
        }
        // An authored letter-spacing declaration wins over the reader default
        // (configLetterSpacing), as inherited values lose to specified ones.
        let tracking = style.letterSpacing ?? style.configLetterSpacing
        if tracking != 0 {
            attributes[.kern] = tracking
        }
        let syntheticBold = FontTraits.syntheticBoldAttributes(
            for: font, isBoldRequested: style.configBold || style.fontWeight >= 600
        )
        attributes.merge(syntheticBold) { _, new in new }
        // The offset second pass needs room: WebKit grows each glyph's advance
        // by the same amount so it does not overlap the next glyph.
        if let offset = (syntheticBold[BrowserTextAttributes.syntheticBoldOffset] as? NSNumber)?.doubleValue {
            let kern = (attributes[.kern] as? NSNumber)?.doubleValue ?? 0
            attributes[.kern] = (kern + offset) as NSNumber
        }
        return attributes
    }

    static func font(
        for style: ComputedStyle,
        resolver: (([String], Int, Bool, CGFloat) -> PlatformFont?)? = nil
    ) -> PlatformFont {
        resolvedFont(for: style, resolver: resolver)
    }
}

/// Retained by the CTRunDelegate; freed by the delegate's dealloc callback.
extension InlineLayout {
    /// One object-replacement character that takes `width` on its line: what a line holds
    /// for a ruby, an inline-block or a picture. For measuring a line's text as it is
    /// shaped, with the same break in kerning either side of the box.
    static func placeholder(width: CGFloat) -> NSAttributedString {
        var callbacks = AtomicInlineBox.callbacks
        let box = AtomicInlineBox(width: width, ascent: 0, descent: 0)
        guard let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque()) else {
            return NSAttributedString()
        }
        return NSAttributedString(string: "\u{FFFC}", attributes: [
            kCTRunDelegateAttributeName as NSAttributedString.Key: delegate,
        ])
    }

    /// One object-replacement character that holds `atomic` on its line as an inline picture
    /// does: its bottom on the baseline, or across a vertical line centred on it
    /// (`AtomicInline.descent`). A gaiji in a ruby's base (`RubyInlineLayout`).
    static func pictureCharacter(_ atomic: AtomicInline, font: PlatformFont) -> NSAttributedString {
        boxCharacter(width: atomic.usedSize.width, ascent: atomic.usedSize.height - atomic.descent,
                     descent: atomic.descent, font: font)
    }

    /// One object-replacement character that takes `width` along its line, `ascent` above
    /// its baseline and `descent` below: a box a line holds, set in `font`.
    static func boxCharacter(width: CGFloat, ascent: CGFloat, descent: CGFloat,
                             font: PlatformFont) -> NSAttributedString {
        var callbacks = AtomicInlineBox.callbacks
        let box = AtomicInlineBox(width: width, ascent: ascent, descent: descent)
        guard let delegate = CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque()) else {
            // Still the box's one character, so the pieces after it keep their offsets.
            return NSAttributedString(string: "\u{FFFC}", attributes: [.font: font])
        }
        return NSAttributedString(string: "\u{FFFC}", attributes: [
            kCTRunDelegateAttributeName as NSAttributedString.Key: delegate,
            .font: font,
        ])
    }
}

private final class AtomicInlineBox {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    init(width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
    }

    static let callbacks: CTRunDelegateCallbacks = {
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { ptr in
                _ = Unmanaged<AtomicInlineBox>.fromOpaque(ptr).takeRetainedValue()
            },
            getAscent: { ptr in
                Unmanaged<AtomicInlineBox>.fromOpaque(ptr).takeUnretainedValue().ascent
            },
            getDescent: { ptr in
                Unmanaged<AtomicInlineBox>.fromOpaque(ptr).takeUnretainedValue().descent
            },
            getWidth: { ptr in
                Unmanaged<AtomicInlineBox>.fromOpaque(ptr).takeUnretainedValue().width
            }
        )
        return callbacks
    }()
}
